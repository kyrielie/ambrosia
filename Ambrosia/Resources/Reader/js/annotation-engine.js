    (function() {
        if (window.__ambrosiaAnnotationEngineInstalled) return;
        window.__ambrosiaAnnotationEngineInstalled = true;

        var SIMILARITY_FLOOR = 0.35;

        if (typeof document !== 'undefined' && document.addEventListener) {
            document.addEventListener('click', function(e) {
                var target = e.target;
                if (!target || !target.closest) return;
                var hl = target.closest('[data-ambrosia-highlight="1"]');
                if (!hl) return;
                var baseHid = hl.getAttribute('data-hl-base');
                if (!baseHid) return;
                e.stopPropagation();
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.highlightTapped) {
                    window.webkit.messageHandlers.highlightTapped.postMessage(JSON.stringify({
                        id: baseHid,
                        x: e.clientX,
                        y: e.clientY
                    }));
                }
            });
        }

        function textIndexFilter(node) {
            if (node.nodeType === 1) {
                var tag = node.tagName;
                if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'NOSCRIPT') {
                    return NodeFilter.FILTER_REJECT;
                }
                if (node.hasAttribute && node.hasAttribute('data-ambrosia-ornament')) {
                    return NodeFilter.FILTER_REJECT;
                }
                return NodeFilter.FILTER_SKIP;
            }
            return NodeFilter.FILTER_ACCEPT;
        }

        function buildTextIndex(root) {
            var target = root || document.body;
            var walker = document.createTreeWalker(
                target,
                NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT,
                { acceptNode: textIndexFilter }
            );
            var nodes = [];
            var offsets = [];
            var parts = [];
            var cum = 0;
            var node;
            while ((node = walker.nextNode()) !== null) {
                nodes.push(node);
                offsets.push(cum);
                parts.push(node.nodeValue || '');
                cum += node.length;
            }
            return {
                nodes: nodes,
                offsets: offsets,
                fullText: parts.join(''),
                length: cum
            };
        }

        function extractContext(fullText, startChar, endChar) {
            var prefixStart = Math.max(0, startChar - 200);
            var suffixEnd = Math.min(fullText.length, endChar + 200);
            return {
                quotePrefix: fullText.slice(prefixStart, startChar),
                quoteSuffix: fullText.slice(endChar, suffixEnd)
            };
        }

        function _isHeadingTag(el) {
            if (!el || el.nodeType !== 1) return false;
            var t = el.tagName;
            return t === 'H1' || t === 'H2' || t === 'H3' || t === 'H4';
        }

        function _lastHeadingInSubtree(root) {
            if (!root || root.nodeType !== 1) return null;
            if (_isHeadingTag(root)) {
                var own = (root.textContent || '').trim();
                if (own.length > 0) return own;
            }
            var list = root.querySelectorAll ? root.querySelectorAll('h1, h2, h3, h4') : [];
            for (var i = list.length - 1; i >= 0; i--) {
                var txt = (list[i].textContent || '').trim();
                if (txt.length > 0) return txt;
            }
            return null;
        }

        function findNearestChapterTitle(node) {
            if (!node || typeof document === 'undefined') return null;
            var cur = node.nodeType === 3 ? node.parentElement : node;
            while (cur && cur !== document.documentElement) {
                if (_isHeadingTag(cur)) {
                    var selfText = (cur.textContent || '').trim();
                    if (selfText.length > 0) return selfText;
                }
                var sib = cur.previousElementSibling;
                while (sib) {
                    var found = _lastHeadingInSubtree(sib);
                    if (found) return found;
                    sib = sib.previousElementSibling;
                }
                cur = cur.parentElement;
            }
            return null;
        }

        function suffixSimilarity(expected, actual) {
            if (!expected && !actual) return 1;
            if (!expected || !actual) return 0;
            var len = Math.min(expected.length, actual.length, 200);
            var matches = 0;
            for (var i = 1; i <= len; i++) {
                if (expected.charCodeAt(expected.length - i) === actual.charCodeAt(actual.length - i)) {
                    matches++;
                } else {
                    break;
                }
            }
            return matches / Math.max(1, Math.min(expected.length, 40));
        }

        function prefixSimilarity(expected, actual) {
            if (!expected && !actual) return 1;
            if (!expected || !actual) return 0;
            var len = Math.min(expected.length, actual.length, 200);
            var matches = 0;
            for (var i = 0; i < len; i++) {
                if (expected.charCodeAt(i) === actual.charCodeAt(i)) {
                    matches++;
                } else {
                    break;
                }
            }
            return matches / Math.max(1, Math.min(expected.length, 40));
        }

        function scoreContext(fullText, start, end, quotePrefix, quoteSuffix) {
            var ctx = extractContext(fullText, start, end);
            var hasPrefix = !!(quotePrefix && quotePrefix.length > 0);
            var hasSuffix = !!(quoteSuffix && quoteSuffix.length > 0);
            if (!hasPrefix && !hasSuffix) return 0.5;
            var pScore = hasPrefix ? suffixSimilarity(quotePrefix, ctx.quotePrefix) : 0;
            var sScore = hasSuffix ? prefixSimilarity(quoteSuffix, ctx.quoteSuffix) : 0;
            if (hasPrefix && hasSuffix) return (pScore + sScore) / 2;
            return hasPrefix ? pScore : sScore;
        }

        function findAllOccurrences(haystack, needle) {
            var results = [];
            if (!needle || needle.length === 0) return results;
            var idx = 0;
            while ((idx = haystack.indexOf(needle, idx)) !== -1) {
                results.push(idx);
                idx += 1;
            }
            return results;
        }

        function normalizeWhitespaceMap(text) {
            var norm = '';
            var map = [];
            var inSpace = false;
            for (var i = 0; i < text.length; i++) {
                var ch = text[i];
                if (/\s/.test(ch)) {
                    if (!inSpace && norm.length > 0) {
                        norm += ' ';
                        map.push(i);
                        inSpace = true;
                    }
                } else {
                    norm += ch;
                    map.push(i);
                    inSpace = false;
                }
            }
            return { norm: norm, map: map };
        }

        function resolvePointAnchor(fullText, item) {
            var start = item.startChar || 0;
            var prefix = item.quotePrefix || '';
            var suffix = item.quoteSuffix || '';

            if (!item.needsReanchor && start >= 0 && start <= fullText.length) {
                if (!prefix && !suffix) {
                    return { matched: true, startChar: start, endChar: start, moved: false };
                }
                var localScore = scoreContext(fullText, start, start, prefix, suffix);
                if (localScore >= 0.75) {
                    return { matched: true, startChar: start, endChar: start, moved: false };
                }
            }

            if (prefix && suffix) {
                var pTail = prefix.slice(-32);
                var sHead = suffix.slice(0, 32);
                var combined = pTail + sHead;
                var hits = findAllOccurrences(fullText, combined);
                if (hits.length > 0) {
                    var bestHit = hits[0] + pTail.length;
                    var bestScore = -1;
                    for (var i = 0; i < hits.length; i++) {
                        var candidate = hits[i] + pTail.length;
                        var sc = scoreContext(fullText, candidate, candidate, prefix, suffix);
                        if (sc > bestScore) {
                            bestScore = sc;
                            bestHit = candidate;
                        }
                    }
                    return {
                        matched: true,
                        startChar: bestHit,
                        endChar: bestHit,
                        moved: bestHit !== start
                    };
                }
            }

            if (prefix && prefix.length >= 12) {
                var pHits = findAllOccurrences(fullText, prefix.slice(-24));
                if (pHits.length > 0) {
                    var pos = pHits[0] + Math.min(24, prefix.length);
                    return { matched: true, startChar: pos, endChar: pos, moved: pos !== start };
                }
            }

            if (suffix && suffix.length >= 12) {
                var sHits = findAllOccurrences(fullText, suffix.slice(0, 24));
                if (sHits.length > 0) {
                    var pos2 = sHits[0];
                    return { matched: true, startChar: pos2, endChar: pos2, moved: pos2 !== start };
                }
            }

            return { matched: false };
        }

        function resolveAnnotationAnchor(fullText, item) {
            if (item.startChar === item.endChar) {
                return resolvePointAnchor(fullText, item);
            }

            var targetText = item.originalText || item.selectedText || '';
            if (!targetText) return { matched: false };

            var start = item.startChar;
            var end = item.endChar;
            if (!item.needsReanchor && start >= 0 && end <= fullText.length) {
                if (fullText.slice(start, end) === targetText) {
                    return { matched: true, startChar: start, endChar: end, moved: false };
                }
            }

            var occurrences = findAllOccurrences(fullText, targetText);
            if (occurrences.length > 0) {
                var bestIdx = -1;
                var bestScore = -1;
                for (var i = 0; i < occurrences.length; i++) {
                    var cand = occurrences[i];
                    var sc = scoreContext(fullText, cand, cand + targetText.length, item.quotePrefix, item.quoteSuffix);
                    if (sc > bestScore) {
                        bestScore = sc;
                        bestIdx = cand;
                    }
                }
                if (bestIdx !== -1 && (occurrences.length === 1 || bestScore >= SIMILARITY_FLOOR)) {
                    return {
                        matched: true,
                        startChar: bestIdx,
                        endChar: bestIdx + targetText.length,
                        moved: bestIdx !== start || (bestIdx + targetText.length) !== end
                    };
                }
            }

            // Whitespace-normalized fallback
            var normTarget = targetText.replace(/\s+/g, ' ').trim();
            if (normTarget.length >= 4) {
                var mapped = normalizeWhitespaceMap(fullText);
                var normOccurrences = findAllOccurrences(mapped.norm, normTarget);
                if (normOccurrences.length > 0) {
                    var bestNormStart = -1;
                    var bestNormEnd = -1;
                    var bestNormScore = -1;
                    for (var ni = 0; ni < normOccurrences.length; ni++) {
                        var nIdx = normOccurrences[ni];
                        if (nIdx + normTarget.length - 1 >= mapped.map.length) continue;
                        var candStart = mapped.map[nIdx];
                        var candEnd = mapped.map[nIdx + normTarget.length - 1] + 1;
                        var nScore = scoreContext(fullText, candStart, candEnd, item.quotePrefix, item.quoteSuffix);
                        if (nScore > bestNormScore) {
                            bestNormScore = nScore;
                            bestNormStart = candStart;
                            bestNormEnd = candEnd;
                        }
                    }
                    if (bestNormStart !== -1 && (normOccurrences.length === 1 || bestNormScore >= SIMILARITY_FLOOR)) {
                        return {
                            matched: true,
                            startChar: bestNormStart,
                            endChar: bestNormEnd,
                            moved: bestNormStart !== start || bestNormEnd !== end
                        };
                    }
                }
            }

            return { matched: false };
        }

        function resolveWorkRoot(node) {
            if (!node || typeof document === 'undefined') return document.body;
            var el = node.nodeType === 3 ? node.parentElement : node;
            if (el && el.closest) {
                var section = el.closest('section[data-spine-index]');
                if (section) return section;
                var work = el.closest('.ambrosia-work');
                if (work) return work;
            }
            return document.body;
        }

        function resolvePointInIndex(index, container, offset) {
            if (!index || index.nodes.length === 0) return 0;
            if (container && container.nodeType === 3) {
                for (var i = 0; i < index.nodes.length; i++) {
                    if (index.nodes[i] === container) {
                        return index.offsets[i] + Math.max(0, Math.min(offset, container.length));
                    }
                }
            }
            if (!container || typeof document === 'undefined') return index.length;
            var targetRange = document.createRange();
            try {
                targetRange.setStart(container, offset);
                targetRange.collapse(true);
            } catch (e) {
                return index.length;
            }
            var nodeRange = document.createRange();
            var lo = 0;
            var hi = index.nodes.length - 1;
            while (lo <= hi) {
                var mid = Math.floor((lo + hi) / 2);
                var n = index.nodes[mid];
                nodeRange.selectNodeContents(n);
                if (targetRange.compareBoundaryPoints(Range.START_TO_END, nodeRange) >= 0) {
                    lo = mid + 1;
                } else if (targetRange.compareBoundaryPoints(Range.START_TO_START, nodeRange) <= 0) {
                    hi = mid - 1;
                } else {
                    return index.offsets[mid];
                }
            }
            if (lo >= index.nodes.length) return index.length;
            return index.offsets[lo];
        }

        function resolveRangeEndpoints(range, root) {
            var workRoot = root || resolveWorkRoot(range.startContainer);
            var index = buildTextIndex(workRoot);
            var pageStart = window._ambrosiaPageStart || 0;
            var startOffset = pageStart + resolvePointInIndex(index, range.startContainer, range.startOffset);
            var endOffset = pageStart + resolvePointInIndex(index, range.endContainer, range.endOffset);
            return {
                startOffset: Math.min(startOffset, endOffset),
                endOffset: Math.max(startOffset, endOffset),
                fullText: index.fullText,
                workRoot: workRoot
            };
        }

        function applyTextEditInIndex(index, startChar, endChar, replacementText) {
            var segments = [];
            for (var i = 0; i < index.nodes.length; i++) {
                var nStart = index.offsets[i];
                var nEnd = nStart + index.nodes[i].length;
                if (nEnd <= startChar) continue;
                if (nStart >= endChar) break;
                segments.push({
                    node: index.nodes[i],
                    from: Math.max(0, startChar - nStart),
                    to: Math.min(index.nodes[i].length, endChar - nStart)
                });
            }
            if (segments.length === 0) return false;
            var first = segments[0];
            var val = first.node.nodeValue || '';
            first.node.nodeValue = val.slice(0, first.from) + replacementText + val.slice(first.to);
            for (var s = 1; s < segments.length; s++) {
                var seg = segments[s];
                var segVal = seg.node.nodeValue || '';
                seg.node.nodeValue = segVal.slice(0, seg.from) + segVal.slice(seg.to);
            }
            return true;
        }

        function wrapRange(index, startChar, endChar, item, useUnderline) {
            var segments = [];
            for (var i = 0; i < index.nodes.length; i++) {
                var nStart = index.offsets[i];
                var nEnd = nStart + index.nodes[i].length;
                if (nEnd <= startChar) continue;
                if (nStart >= endChar) break;
                segments.push({
                    node: index.nodes[i],
                    from: Math.max(0, startChar - nStart),
                    to: Math.min(index.nodes[i].length, endChar - nStart)
                });
            }
            if (segments.length === 0) return;

            var hid = (item.id || '').replace(/-/g, '');
            if (document.getElementById('hl-' + hid + '-0') || document.getElementById('hl-' + hid)) return;

            for (var si = 0; si < segments.length; si++) {
                var seg = segments[si];
                var txtNode = seg.node;
                var parent = txtNode.parentNode;
                if (!parent) continue;

                var segText = (txtNode.nodeValue || '').slice(seg.from, seg.to);
                if (segments.length > 1 && !/\S/.test(segText)) continue;

                var before = seg.from > 0 ? txtNode.splitText(seg.from) : txtNode;
                if ((seg.to - seg.from) < before.length) {
                    before.splitText(seg.to - seg.from);
                }

                var el = document.createElement(item.hasHighlight === false ? 'span' : 'mark');
                el.id = 'hl-' + hid + (segments.length === 1 ? '' : '-' + si);
                el.className = item.hasHighlight === false ? 'ambrosia-edit-only' : 'ambrosia-highlight';
                el.setAttribute('data-ambrosia-highlight', '1');
                el.setAttribute('data-hl-base', hid);
                if (item.hasHighlight !== false) {
                    el.setAttribute('data-annotation-color', item.colorKey || 'yellow');
                    if (useUnderline) el.setAttribute('data-overlap', 'underline');
                }
                /* Delegated click listener on document handles highlightTapped. */

                parent.insertBefore(el, before);
                el.appendChild(before);
            }
        }

        function decodeBase64UTF8(base64) {
            var bin = atob(base64);
            var bytes = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) {
                bytes[i] = bin.charCodeAt(i);
            }
            if (typeof TextDecoder !== 'undefined') {
                return new TextDecoder().decode(bytes);
            }
            return decodeURIComponent(escape(bin));
        }

        function renderGroupInRoot(root, items, reanchored, orphanedIDs) {
            var pageStart = window._ambrosiaPageStart || 0;
            var pageEnd = window._ambrosiaPageEnd || Number.MAX_SAFE_INTEGER;
            var index = buildTextIndex(root);
            var resolved = [];

            for (var i = 0; i < items.length; i++) {
                var item = items[i];
                var localItem = pageStart > 0 ? Object.assign({}, item, {
                    startChar: (typeof item.startChar === 'number') ? (item.startChar - pageStart) : item.startChar,
                    endChar: (typeof item.endChar === 'number') ? (item.endChar - pageStart) : item.endChar
                }) : item;
                var res = resolveAnnotationAnchor(index.fullText, localItem);
                if (!res.matched) {
                    orphanedIDs.push(item.id);
                    continue;
                }
                var globalStart = res.startChar + pageStart;
                var globalEnd = res.endChar + pageStart;
                if (res.moved || item.needsReanchor) {
                    var ctx = extractContext(index.fullText, res.startChar, res.endChar);
                    var anchorNode = null;
                    for (var ni = 0; ni < index.nodes.length; ni++) {
                        var nStart = index.offsets[ni];
                        var nEnd = nStart + (index.nodes[ni].length || 0);
                        if (res.startChar >= nStart && res.startChar <= nEnd) {
                            anchorNode = index.nodes[ni];
                            break;
                        }
                    }
                    reanchored.push({
                        id: item.id,
                        startChar: globalStart,
                        endChar: globalEnd,
                        quotePrefix: ctx.quotePrefix,
                        quoteSuffix: ctx.quoteSuffix,
                        chapterTitle: findNearestChapterTitle(anchorNode)
                    });
                }
                resolved.push({
                    item: item,
                    startChar: globalStart,
                    endChar: globalEnd
                });
            }

            // Apply non-destructive text edits in descending offset order before wrapping marks.
            var edits = resolved.filter(function(r) {
                return r.item.originalText !== null && r.item.originalText !== undefined &&
                       r.item.replacementText !== null && r.item.replacementText !== undefined;
            }).sort(function(a, b) { return b.startChar - a.startChar; });

            if (edits.length > 0) {
                for (var e = 0; e < edits.length; e++) {
                    var ed = edits[e];
                    var localStart = ed.startChar - pageStart;
                    var localEnd = ed.endChar - pageStart;
                    if (localStart >= 0 && localEnd <= index.length) {
                        var delta = ed.item.replacementText.length - (ed.endChar - ed.startChar);
                        applyTextEditInIndex(index, localStart, localEnd, ed.item.replacementText);
                        ed.endChar = ed.startChar + ed.item.replacementText.length;
                        for (var r = 0; r < resolved.length; r++) {
                            if (resolved[r].startChar > ed.startChar) {
                                resolved[r].startChar += delta;
                                resolved[r].endChar += delta;
                            }
                        }
                        if (pageEnd < Number.MAX_SAFE_INTEGER) {
                            pageEnd += delta;
                            window._ambrosiaPageEnd = pageEnd;
                        }
                        index = buildTextIndex(root);
                    }
                }
            }

            // Filter to ranged/edited items visible in the current page slice and sort longest-first.
            var renderables = resolved.filter(function(r) {
                return r.endChar > r.startChar && r.endChar > pageStart && r.startChar < pageEnd;
            }).sort(function(a, b) {
                return (b.endChar - b.startChar) - (a.endChar - a.startChar);
            });

            var renderedHighlightRanges = [];
            for (var k = 0; k < renderables.length; k++) {
                var cur = renderables[k];
                var s = Math.max(cur.startChar, pageStart) - pageStart;
                var en = Math.min(cur.endChar, pageEnd) - pageStart;
                cur._s = s;
                cur._en = en;
                var overlaps = false;
                if (en > s) {
                    for (var rr = 0; rr < renderedHighlightRanges.length; rr++) {
                        if (s < renderedHighlightRanges[rr].end && en > renderedHighlightRanges[rr].start) {
                            overlaps = true;
                            break;
                        }
                    }
                    if (cur.item.hasHighlight !== false) {
                        renderedHighlightRanges.push({ start: s, end: en });
                    }
                }
                cur._overlaps = overlaps;
            }

            // Wrap in descending start offset order so earlier text-node offsets stay valid without O(N^2) rebuilds.
            renderables.sort(function(a, b) {
                if (b._s !== a._s) return b._s - a._s;
                return b._en - a._en;
            });

            var lastWrappedStart = Number.MAX_SAFE_INTEGER;
            for (var w = 0; w < renderables.length; w++) {
                var itemToWrap = renderables[w];
                if (itemToWrap._en <= itemToWrap._s) continue;
                if (itemToWrap._en > lastWrappedStart) {
                    index = buildTextIndex(root);
                }
                wrapRange(index, itemToWrap._s, itemToWrap._en, itemToWrap.item, itemToWrap._overlaps);
                if (itemToWrap._s < lastWrappedStart) {
                    lastWrappedStart = itemToWrap._s;
                }
            }
        }

        function renderBatchEncoded(payloadBase64) {
            var jsonStr = decodeBase64UTF8(payloadBase64);
            var payload = JSON.parse(jsonStr);
            var items = payload.annotations || [];
            var workRoot = document.body;
            if (payload.workCalibreID !== undefined && payload.workCalibreID !== null) {
                var scoped = document.querySelector('.ambrosia-work[data-work-calibre-id="' + payload.workCalibreID + '"]');
                if (scoped) workRoot = scoped;
            }

            var reanchored = [];
            var orphanedIDs = [];
            var workSections = workRoot.querySelectorAll('section[data-spine-index]');

            if (workSections && workSections.length > 0) {
                // Scroll mode: unify on spine-local UTF-16 coordinates (D8), grouping annotations by section.
                var groups = [];
                var groupByKey = {};
                for (var i = 0; i < items.length; i++) {
                    var item = items[i];
                    var sec = null;
                    if (typeof item.spineIndex === 'number' && item.spineIndex >= 0 && item.spineIndex < workSections.length) {
                        sec = workSections[item.spineIndex];
                    } else if (typeof item.spineIndex === 'number') {
                        sec = workRoot.querySelector('section[data-spine-index="' + item.spineIndex + '"]');
                    }
                    var targetRoot = sec || workRoot;
                    var key = sec ? ('s:' + (sec.getAttribute('data-spine-index') || i)) : 'work';
                    if (!groupByKey[key]) {
                        groupByKey[key] = { root: targetRoot, items: [] };
                        groups.push(groupByKey[key]);
                    }
                    groupByKey[key].items.push(item);
                }
                for (var g = 0; g < groups.length; g++) {
                    renderGroupInRoot(groups[g].root, groups[g].items, reanchored, orphanedIDs);
                }
            } else {
                renderGroupInRoot(workRoot, items, reanchored, orphanedIDs);
            }

            return JSON.stringify({ reanchored: reanchored, orphanedIDs: orphanedIDs });
        }

        // Shared overlay flash helpers available in both Scroll and Paginated modes (P3-07, P3-11).
        function _clearOverlay(id) {
            var existing = document.getElementById(id);
            if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
        }

        function _resolveOverlayRoot(spineIndex) {
            if (spineIndex !== undefined && spineIndex !== null) {
                return document.querySelector('section[data-spine-index="' + spineIndex + '"]') || document.body;
            }
            return document.body;
        }

        function _nodeAtCharInIndex(offset, idx) {
            if (!idx || idx.nodes.length === 0) return null;
            var clamped = Math.max(0, Math.min(offset, idx.length));
            for (var i = 0; i < idx.nodes.length; i++) {
                var nStart = idx.offsets[i];
                var nEnd = nStart + idx.nodes[i].length;
                if (clamped <= nEnd) {
                    return { node: idx.nodes[i], localOffset: clamped - nStart, total: idx.length };
                }
            }
            var last = idx.nodes[idx.nodes.length - 1];
            return { node: last, localOffset: last.length, total: idx.length };
        }

        function _renderOverlayFlash(id, startOffset, endOffset, rectStyle, holdMs, fadeMs, root, prebuiltIndex) {
            _clearOverlay(id);
            var scope = root || document.body;
            var idx = prebuiltIndex || buildTextIndex(scope);
            var pos = _nodeAtCharInIndex(startOffset, idx);
            var endPos = _nodeAtCharInIndex(endOffset, idx);
            if (!pos || !endPos) return false;
            var range = document.createRange();
            range.setStart(pos.node, pos.localOffset);
            range.setEnd(endPos.node, endPos.localOffset);
            var rects = range.getClientRects();
            if (!rects || rects.length === 0) return false;
            var overlay = document.createElement('ambrosia-flash');
            overlay.id = id;
            var fadeSec = (fadeMs / 1000).toFixed(2);
            overlay.style.cssText =
                'position:fixed !important;left:0 !important;top:0 !important;width:0 !important;height:0 !important;' +
                'pointer-events:none !important;z-index:2147483646 !important;opacity:1;transition:opacity ' + fadeSec + 's;';
            for (var i = 0; i < rects.length; i++) {
                var r = rects[i];
                if (r.width <= 0 || r.height <= 0) continue;
                var box = document.createElement('ambrosia-flash-rect');
                box.style.cssText =
                    'position:fixed !important;left:' + r.left + 'px !important;top:' + r.top + 'px !important;' +
                    'width:' + r.width + 'px !important;height:' + r.height + 'px !important;' +
                    'pointer-events:none !important;' + rectStyle;
                overlay.appendChild(box);
            }
            if (!overlay.firstChild) return false;
            (document.documentElement || document.body).appendChild(overlay);
            setTimeout(function() {
                overlay.style.opacity = '0';
                setTimeout(function() {
                    if (overlay.parentNode) overlay.parentNode.removeChild(overlay);
                }, fadeMs);
            }, holdMs);
            return true;
        }

        if (!window.ambrosiaHighlight) {
            window.ambrosiaHighlight = function(offset, spineIndex) {
                var root = _resolveOverlayRoot(spineIndex);
                if (window.ambrosiaNavigateToOffset) {
                    window.ambrosiaNavigateToOffset(offset);
                }
                var idx = buildTextIndex(root);
                var endOffset = Math.min(offset + 80, idx.length);
                _renderOverlayFlash(
                    '__ambrosia_highlight__',
                    offset,
                    endOffset,
                    'background-color:rgba(255,214,10,0.45);border-radius:2px;',
                    500,
                    1500,
                    root,
                    idx
                );
            };
        }

        if (!window.ambrosiaGlowPassage) {
            window.ambrosiaGlowPassage = function(offset, length, anchorPhrase, spineIndex) {
                var root = _resolveOverlayRoot(spineIndex);
                var idx = buildTextIndex(root);
                var targetLength = (length > 0) ? Math.min(length, 300) : 100;
                var endOffset = Math.min(offset + targetLength, idx.length);
                if (!_renderOverlayFlash(
                    '__ambrosia_passage_glow__',
                    offset,
                    endOffset,
                    'background-color:rgba(255,200,0,0.35);box-shadow:0 0 8px rgba(255,200,0,0.45);border-radius:4px;',
                    1500,
                    2000,
                    root,
                    idx
                )) {
                    window.ambrosiaHighlight(offset, spineIndex);
                }
            };
        }

        window.ambrosiaAnnotationEngine = {
            buildTextIndex: buildTextIndex,
            resolveRangeEndpoints: resolveRangeEndpoints,
            resolveWorkRoot: resolveWorkRoot,
            extractContext: extractContext,
            findNearestChapterTitle: findNearestChapterTitle,
            resolveAnnotationAnchor: resolveAnnotationAnchor,
            renderBatchEncoded: renderBatchEncoded
        };
    })();
