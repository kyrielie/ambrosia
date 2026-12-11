    (function () {
    'use strict';

    // ─── Layout metrics (read from computed style, not from Swift) ────────────

    var _colAndGap     = 0;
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
    var colGap   = parseFloat(cs.columnGap)   || 0;
    _colAndGap   = colWidth + colGap;

    if (_colAndGap <= 0) {
    // Fallback: divide viewport by colsPerScreen
    _colAndGap = window.innerWidth / _colsPerScreen;
    }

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

    window.ambrosiaColumnCount = function () {
    if (!_ready || _colAndGap <= 0) return 1;
    var cs  = window.getComputedStyle(document.documentElement);
    var gap = parseFloat(cs.columnGap) || 0;
    var sw  = document.documentElement.scrollWidth;
    return Math.max(1, Math.round((sw + gap) / _colAndGap));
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

    window.ambrosiaScrollToColumn = function (n) {
    if (!_ready) return;
    var max = window.ambrosiaColumnCount() - 1;
    var col = Math.max(0, Math.min(Math.round(n), max));
    var target = col * _colAndGap;
    window.scrollTo({ left: target, top: 0, behavior: 'instant' });
    document.documentElement.style.transform = '';
    document.body.style.transform = '';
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
    window.ambrosiaScrollToColumn(next);
    _postPositionUpdate();
    };

    window.ambrosiaPrevPage = function () {
    if (!_ready) return;
    var cur = window.ambrosiaCurrentColumn();
    if (cur === 0) {
    _postPageAction('prevSpineItem');
    return;
    }
    window.ambrosiaScrollToColumn(Math.max(0, cur - _colsPerScreen));
    _postPositionUpdate();
    };

    // ─── Navigate to char offset ──────────────────────────────────────────────
    //
    // Inserts a zero-size marker at the UTF-16 char offset, reads its X position,
    // and snaps to the containing column. Consistent with HighlightBridge's
    // offset convention: UTF-16 code units, text nodes only.

    window.ambrosiaNavigateToOffset = function (charOffset) {
    if (!_ready) return;
    document.documentElement.style.transform = '';
    document.body.style.transform = '';
    var pos = _nodeAtChar(charOffset);
    if (!pos) return;
    var range = document.createRange();
    range.setStart(pos.node, pos.localOffset);
    range.collapse(true);
    var marker = document.createElement('span');
    marker.style.cssText = 'display:inline;font-size:0;line-height:0;';
    range.insertNode(marker);
    var docX = marker.getBoundingClientRect().left + window.scrollX;
    marker.parentNode.removeChild(marker);
    var padLeft = parseFloat(getComputedStyle(document.documentElement).paddingLeft) || 0;
    var col = _colAndGap > 0 ? Math.max(0, Math.floor((docX - padLeft) / _colAndGap)) : 0;
    window.ambrosiaScrollToColumn(col);
    _postPositionUpdate();
    };

    window.ambrosiaScrollToAnchor = function (id) {
    if (!_ready) return;
    document.documentElement.style.transform = '';
    document.body.style.transform = '';
    var el = document.getElementById(id)
    || document.getElementsByName(id)[0];
    if (!el) return;
    var docX = el.getBoundingClientRect().left + window.scrollX;
    var padLeft = parseFloat(getComputedStyle(document.documentElement).paddingLeft) || 0;
    var col = _colAndGap > 0 ? Math.max(0, Math.floor((docX - padLeft) / _colAndGap)) : 0;
    window.ambrosiaScrollToColumn(col);
    _postPositionUpdate();
    };

    // ─── Highlight (find / bookmark flash) ───────────────────────────────────

    function _clearOverlay(id) {
    var existing = document.getElementById(id);
    if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
    }

    function _renderOverlayFlash(id, startOffset, endOffset, rectStyle, holdMs, fadeMs, root) {
    _clearOverlay(id);
    var scope = root || document.body;
    var total = _countAllChars(scope);
    var pos = _nodeAtChar(Math.max(0, Math.min(startOffset, total)), scope);
    var endPos = _nodeAtChar(Math.max(0, Math.min(endOffset, total)), scope);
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
    var endOffset = Math.min(offset + 80, _countAllChars(root));
    _renderOverlayFlash(
    '__ambrosia_highlight__',
    offset,
    endOffset,
    'background-color:rgba(255,214,10,0.45);border-radius:2px;',
    500,
    1500,
    root
    );
    };

    window.ambrosiaGlowPassage = function (offset, length, anchorPhrase, spineIndex) {
    var root = (spineIndex !== undefined && spineIndex !== null)
    ? (document.querySelector('section[data-spine-index="' + spineIndex + '"]') || document.body)
    : document.body;
    var targetLength = (length > 0) ? Math.min(length, 300) : 100;
    var endOffset = Math.min(offset + targetLength, _countAllChars(root));
    if (!_renderOverlayFlash(
    '__ambrosia_passage_glow__',
    offset,
    endOffset,
    'background-color:rgba(255,200,0,0.35);box-shadow:0 0 8px rgba(255,200,0,0.45);border-radius:4px;',
    1500,
    2000,
    root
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

    function _postPositionUpdate() {
    window.webkit.messageHandlers.positionUpdate.postMessage(
    JSON.stringify({
    fraction:     window.ambrosiaProgressFraction(),
    column:       window.ambrosiaCurrentColumn(),
    totalColumns: window.ambrosiaColumnCount()
    })
    );
    }

    function _countAllChars(root) {
    var walker = document.createTreeWalker(root || document.body, NodeFilter.SHOW_TEXT, null);
    var n, total = 0;
    while ((n = walker.nextNode()) !== null) total += n.length;
    return total;
    }

    function _nodeAtChar(globalOffset, root) {
    var walker = document.createTreeWalker(root || document.body, NodeFilter.SHOW_TEXT, null);
    var rem = globalOffset, n;
    while ((n = walker.nextNode()) !== null) {
    if (rem <= n.length) return { node: n, localOffset: rem };
    rem -= n.length;
    }
    return n ? { node: n, localOffset: n.length } : null;
    }

    // Global UTF-16 offset for a DOM node + local offset.
    // Called by HighlightBridge from JS selection events.
    window.ambrosiaCharOffset = function (node, localOffset) {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
    var count = 0, current;
    while ((current = walker.nextNode()) !== null) {
    if (current === node) return count + localOffset;
    count += current.length;
    }
    return count + localOffset;
    };

    })();
