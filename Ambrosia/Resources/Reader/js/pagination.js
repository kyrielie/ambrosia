    (function () {
    'use strict';
    if (window.__ambrosiaPaginationInstalled) return;
    window.__ambrosiaPaginationInstalled = true;

    // ─── Layout metrics (read from computed style, not from Swift) ────────────

    var _colAndGap     = 0;
    var _colGap        = 0;
    var _totalColumns  = 0;
    var _colsPerScreen = 1;
    var _ready         = false;

    // ─── Setup ────────────────────────────────────────────────────────────────
    //
    // Called once after didFinish. colsPerScreen is the only value Swift needs
    // to pass — everything else is read from the already-applied CSS.

    window.ambrosiaSetup = function (colsPerScreen) {
    _colsPerScreen = colsPerScreen || 1;

    // Read the column width and gap from computed style on :root.
    // These are set by the pre-loaded CSS, so they are already correct.
    var cs = window.getComputedStyle(document.documentElement);
    var colWidth = parseFloat(cs.columnWidth) || window.innerWidth;
    _colGap      = parseFloat(cs.columnGap)   || 0;
    _colAndGap   = colWidth + _colGap;

    if (_colAndGap <= 0) {
    // Fallback: divide viewport by colsPerScreen
    _colAndGap = window.innerWidth / _colsPerScreen;
    }

    _totalColumns = 0;
    _ready = true;
    window._colAndGap = _colAndGap;

    // Prevent margin-collapse from creating a blank leading column.
    var first = _firstElementChild(document.body);
    if (first) {
    first.style.setProperty('break-before', 'avoid', 'important');
    if (first.tagName && first.tagName.toLowerCase() === 'div') {
    var inner = _firstElementChild(first);
    if (inner) inner.style.setProperty('break-before', 'avoid', 'important');
    }
    }
    };

    function _firstElementChild(parent) {
    var c = parent ? parent.firstChild : null, limit = 20;
    while (c && limit-- > 0) {
    if (c.nodeType === 1) return c;
    c = c.nextSibling;
    }
    return null;
    }

    // ─── Column count ──────────────────────────────────────────────────────────
    //
    // scrollWidth on :root (`html`) is authoritative because `paginatedColumnCSS`
    // keeps horizontal padding at 0 on `html` and places horizontal reading
    // margins on `body` instead (`colWidth = vw, colGap = 0` in 1-col; `colGap =
    // vw % colsPerScreen` in multi-col). With zero horizontal padding on `html`,
    // `scrollWidth` is `n * colAndGap - gap`, so `window.scrollX` reaches the
    // final column exactly with no trailing-padding clamp.

    window.ambrosiaColumnCount = function (force) {
    if (!_ready || _colAndGap <= 0) return 1;
    if (!force && _totalColumns > 0) return _totalColumns;
    var sw = document.documentElement.scrollWidth;
    _totalColumns = Math.max(1, Math.round((sw + _colGap) / _colAndGap));
    return _totalColumns;
    };

    window.ambrosiaRefreshColumnCount = function () {
    if (!_ready || _colAndGap <= 0) return 1;
    var total = window.ambrosiaColumnCount(true);
    var cur = Math.min(window.ambrosiaCurrentColumn(), total - 1);
    _postPositionUpdate(cur, total);
    return total;
    };

    // ─── Current column ───────────────────────────────────────────────────────
    //
    // Uses round() on scrollX / colAndGap so sub-pixel rounding or minor scroll
    // settling still resolves cleanly to the nearest column boundary.

    window.ambrosiaCurrentColumn = function () {
    if (!_ready || _colAndGap <= 0) return 0;
    return Math.max(0, Math.round(window.scrollX / _colAndGap));
    };

    // ─── Scroll to column n ───────────────────────────────────────────────────

    window.ambrosiaScrollToColumn = function (n, knownTotal) {
    if (!_ready) return 0;
    var total = (typeof knownTotal === 'number' && knownTotal > 0) ? knownTotal : window.ambrosiaColumnCount();
    var max = total - 1;
    var col = Math.max(0, Math.min(Math.round(n), max));
    var target = col * _colAndGap;
    window.scrollTo({ left: target, top: 0, behavior: 'instant' });
    if (document.documentElement.style.transform) document.documentElement.style.transform = '';
    if (document.body.style.transform) document.body.style.transform = '';
    return col;
    };

    // ─── Progress fraction (0–1) ──────────────────────────────────────────────

    window.ambrosiaProgressFraction = function () {
    var total = window.ambrosiaColumnCount();
    if (total <= _colsPerScreen) return 1.0;
    var denom = total - _colsPerScreen;
    return Math.min(1.0, window.ambrosiaCurrentColumn() / denom);
    };

    window.ambrosiaScrollToFraction = function (frac) {
    if (!_ready) return;
    var total = window.ambrosiaColumnCount();
    var denom = total - _colsPerScreen;
    var col   = denom > 0 ? Math.round(Math.max(0, Math.min(1, frac)) * denom) : 0;
    window.ambrosiaScrollToColumn(col);
    };

    // ─── Page navigation ──────────────────────────────────────────────────────

    window.ambrosiaNextPage = function () {
    if (!_ready) return;
    var cur   = window.ambrosiaCurrentColumn();
    var total = window.ambrosiaColumnCount();
    var next  = cur + _colsPerScreen;
    if (next >= total) {
    _postPageAction('nextSpineItem');
    return;
    }
    var landed = window.ambrosiaScrollToColumn(next, total);
    _postPositionUpdate(landed, total);
    };

    window.ambrosiaPrevPage = function () {
    if (!_ready) return;
    var cur = window.ambrosiaCurrentColumn();
    if (cur === 0) {
    _postPageAction('prevSpineItem');
    return;
    }
    var total = window.ambrosiaColumnCount();
    var landed = window.ambrosiaScrollToColumn(Math.max(0, cur - _colsPerScreen), total);
    _postPositionUpdate(landed, total);
    };

    // ─── Navigate to char offset ──────────────────────────────────────────────
    //
    // Inserts a zero-size marker at the UTF-16 char offset, reads its X position,
    // and snaps to the containing column. Consistent with HighlightBridge's
    // offset convention: UTF-16 code units, text nodes only.

    window.ambrosiaNavigateToOffset = function (charOffset) {
    if (!_ready) return;
    if (document.documentElement.style.transform) document.documentElement.style.transform = '';
    if (document.body.style.transform) document.body.style.transform = '';
    var pos = _nodeAtChar(charOffset);
    if (!pos) return;
    var range = document.createRange();
    range.setStart(pos.node, pos.localOffset);
    range.collapse(true);
    var rect = range.getBoundingClientRect();
    var docX;
    if (rect && (rect.width > 0 || rect.height > 0 || rect.left !== 0 || rect.top !== 0)) {
        docX = rect.left + window.scrollX;
    } else {
        var marker = document.createElement('span');
        marker.style.cssText = 'display:inline;font-size:0;line-height:0;';
        range.insertNode(marker);
        docX = marker.getBoundingClientRect().left + window.scrollX;
        marker.parentNode.removeChild(marker);
    }
    var col = _colAndGap > 0 ? Math.max(0, Math.floor(docX / _colAndGap)) : 0;
    var total = window.ambrosiaColumnCount();
    var landed = window.ambrosiaScrollToColumn(col, total);
    _postPositionUpdate(landed, total);
    };

    window.ambrosiaScrollToAnchor = function (id) {
    if (!_ready) return;
    if (document.documentElement.style.transform) document.documentElement.style.transform = '';
    if (document.body.style.transform) document.body.style.transform = '';
    var el = document.getElementById(id)
    || document.getElementsByName(id)[0];
    if (!el) return;
    var docX = el.getBoundingClientRect().left + window.scrollX;
    var col = _colAndGap > 0 ? Math.max(0, Math.floor(docX / _colAndGap)) : 0;
    var total = window.ambrosiaColumnCount();
    var landed = window.ambrosiaScrollToColumn(col, total);
    _postPositionUpdate(landed, total);
    };

    // ─── Highlight (find / bookmark flash) ───────────────────────────────────

    function _clearOverlay(id) {
    var existing = document.getElementById(id);
    if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
    }

    function _buildTextIndex(scope) {
    if (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex) {
    return window.ambrosiaAnnotationEngine.buildTextIndex(scope || document.body);
    }
    var walker = document.createTreeWalker(scope || document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, _textIndexFilter);
    var nodes = [], offsets = [], total = 0, n;
    while ((n = walker.nextNode()) !== null) {
    if (n.nodeType !== 3) continue;
    nodes.push(n);
    offsets.push(total);
    total += n.length;
    }
    return { nodes: nodes, offsets: offsets, length: total };
    }

    function _nodeAtCharInIndex(idx, globalOffset) {
    if (!idx || idx.nodes.length === 0) return null;
    var clamped = Math.max(0, Math.min(globalOffset, idx.length));
    for (var i = 0; i < idx.nodes.length; i++) {
    var start = idx.offsets[i];
    var end = start + idx.nodes[i].length;
    if (clamped <= end) {
    return { node: idx.nodes[i], localOffset: clamped - start };
    }
    }
    var last = idx.nodes[idx.nodes.length - 1];
    return { node: last, localOffset: last.length };
    }

    function _renderOverlayFlash(id, startOffset, endOffset, rectStyle, holdMs, fadeMs, root, prebuiltIndex) {
    _clearOverlay(id);
    var scope = root || document.body;
    var idx = prebuiltIndex || _buildTextIndex(scope);
    var pos = _nodeAtCharInIndex(idx, startOffset);
    var endPos = _nodeAtCharInIndex(idx, endOffset);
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
    setTimeout(function () {
    overlay.style.opacity = '0';
    setTimeout(function () {
    if (overlay.parentNode) overlay.parentNode.removeChild(overlay);
    }, fadeMs);
    }, holdMs);
    return true;
    }

    window.ambrosiaHighlight = function (offset, spineIndex) {
    var root = (spineIndex !== undefined && spineIndex !== null)
    ? (document.querySelector('section[data-spine-index="' + spineIndex + '"]') || document.body)
    : document.body;
    if (window.ambrosiaNavigateToOffset) {
    window.ambrosiaNavigateToOffset(offset);
    }
    var idx = _buildTextIndex(root);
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

    window.ambrosiaGlowPassage = function (offset, length, anchorPhrase, spineIndex) {
    var root = (spineIndex !== undefined && spineIndex !== null)
    ? (document.querySelector('section[data-spine-index="' + spineIndex + '"]') || document.body)
    : document.body;
    var idx = _buildTextIndex(root);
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

    // ─── Metrics (used by Swift to read column count after load) ─────────────

    window.ambrosiaPaginationMetrics = function () {
    return JSON.stringify({
    colAndGap: _colAndGap,
    colsPerScreen: _colsPerScreen,
    scrollWidth: document.documentElement.scrollWidth,
    innerWidth: window.innerWidth,
    columns: window.ambrosiaColumnCount(),
    ready: _ready
    });
    };

    // ─── Internal helpers ─────────────────────────────────────────────────────

    function _postPageAction(action) {
    window.webkit.messageHandlers.pageAction.postMessage(
    JSON.stringify({ action: action })
    );
    }

    function _postPositionUpdate(knownCol, knownTotal) {
    var total = (typeof knownTotal === 'number' && knownTotal > 0) ? knownTotal : window.ambrosiaColumnCount();
    var col = (typeof knownCol === 'number' && knownCol >= 0) ? knownCol : window.ambrosiaCurrentColumn();
    var frac = total <= _colsPerScreen ? 1.0 : Math.min(1.0, col / (total - _colsPerScreen));
    window.webkit.messageHandlers.positionUpdate.postMessage(
    JSON.stringify({
    fraction:     frac,
    column:       col,
    totalColumns: total
    })
    );
    }

    var _textIndexFilter = {
    acceptNode: function (node) {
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
    };

    function _countAllChars(root) {
    var walker = document.createTreeWalker(root || document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, _textIndexFilter);
    var n, total = 0;
    while ((n = walker.nextNode()) !== null) total += n.length;
    return total;
    }

    function _nodeAtChar(globalOffset, root) {
    var walker = document.createTreeWalker(root || document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, _textIndexFilter);
    var rem = globalOffset, n, lastNode = null;
    while ((n = walker.nextNode()) !== null) {
    lastNode = n;
    if (rem <= n.length) return { node: n, localOffset: rem };
    rem -= n.length;
    }
    return lastNode ? { node: lastNode, localOffset: lastNode.length } : null;
    }

    // Global UTF-16 offset for a DOM node + local offset.
    // Called by HighlightBridge from JS selection events.
    window.ambrosiaCharOffset = function (node, localOffset) {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, _textIndexFilter);
    var count = 0, current;
    while ((current = walker.nextNode()) !== null) {
    if (current === node) return count + localOffset;
    count += current.length;
    }
    return count + localOffset;
    };

    })();
