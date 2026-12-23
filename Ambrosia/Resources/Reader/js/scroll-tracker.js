var __ambrosiaCachedSections = null;
window.ambrosiaInvalidateSectionCache = function() {
    __ambrosiaCachedSections = null;
};
function ambrosiaSpineFraction(targetY) {
    if (!__ambrosiaCachedSections || (__ambrosiaCachedSections.length > 0 && !__ambrosiaCachedSections[0].isConnected)) {
        __ambrosiaCachedSections = Array.prototype.slice.call(document.querySelectorAll('section[data-spine-index]'));
    }
    var sections = __ambrosiaCachedSections;
    var best = null;
    for (var i = 0; i < sections.length; i++) {
        var el = sections[i];
        if (el.offsetTop <= targetY) { best = el; } else { break; }
    }
    if (!best) best = sections[0];
    if (!best) return { spineIndex: 0, fraction: 0, element: null };
    var idx = parseInt(best.getAttribute('data-spine-index'), 10) || 0;
    var top = best.offsetTop;
    var height = best.offsetHeight || 1;
    var fraction = (targetY - top) / height;
    fraction = Math.max(0, Math.min(1, fraction));
    return { spineIndex: idx, fraction: fraction, element: best };
}
// Scopes character-offset counting to the enclosing .ambrosia-work
// container (present only in a merged series read), so offsets stay
// local to the owning work instead of cumulative across the whole
// series merge. Falls back to document.body for a single-book read.
// Mirrors HighlightBridge.selectionListenerJS's copy of this same
// function — the two must stay in sync (see Task 2c).
function ambrosiaWorkRootFor(el) {
    var node = el;
    while (node) {
        if (node.classList && node.classList.contains('ambrosia-work')) return node;
        node = node.parentElement;
    }
    return document.body;
}
