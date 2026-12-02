(function() {
    if (window.__ambrosiaHighlightListenerInstalled) return;
    window.__ambrosiaHighlightListenerInstalled = true;

    function resolveSpineIndex(node) {
        var el = node && node.nodeType === 3 ? node.parentElement : node;
        if (el && el.closest) {
            var sec = el.closest('section[data-spine-index]');
            if (sec) {
                var parsed = parseInt(sec.getAttribute('data-spine-index'), 10);
                if (!isNaN(parsed)) return parsed;
            }
        }
        return window.currentSpineIndex || 0;
    }

    document.addEventListener('mouseup', function(e) {
        var sel = window.getSelection();
        if (!sel || sel.isCollapsed || sel.toString().trim().length === 0) return;
        var eng = window.ambrosiaAnnotationEngine;
        if (!eng || !eng.resolveRangeEndpoints) return;

        var range = sel.getRangeAt(0);
        var resolved = eng.resolveRangeEndpoints(range);
        var startChar  = resolved.startOffset;
        var endChar    = resolved.endOffset;
        var spineIndex = resolveSpineIndex(range.startContainer);
        var fullText   = resolved.fullText || '';
        var pageStart  = window._ambrosiaPageStart || 0;
        var localStart = Math.max(0, startChar - pageStart);
        var localEnd   = Math.max(localStart, endChar - pageStart);
        var quotePrefix = fullText.slice(Math.max(0, localStart - 200), localStart);
        var quoteSuffix = fullText.slice(localEnd, Math.min(fullText.length, localEnd + 200));
        var chapterTitle = eng.findNearestChapterTitle(range.startContainer);

        // Cursor position at mouseup: clientX/Y is viewport-relative.
        var cursorX = e.clientX;
        var cursorY = e.clientY;

        window.__ambrosiaPendingAnnotation = {
            startChar: startChar, endChar: endChar,
            selectedText: sel.toString(), spineIndex: spineIndex,
            quotePrefix: quotePrefix, quoteSuffix: quoteSuffix,
            chapterTitle: chapterTitle
        };

        window.webkit.messageHandlers.highlightAdded.postMessage(JSON.stringify({
            startChar: startChar, endChar: endChar,
            selectedText: sel.toString(), spineIndex: spineIndex,
            quotePrefix: quotePrefix, quoteSuffix: quoteSuffix,
            chapterTitle: chapterTitle,
            cursorX: cursorX, cursorY: cursorY
        }));
    });
})();
