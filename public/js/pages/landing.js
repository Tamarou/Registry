// ABOUTME: Moves the landing page's floating shapes as the page scrolls, the first faster than the rest.
// ABOUTME: It moves them at most once a frame.
(function () {
    'use strict';

    const shapes = document.querySelectorAll('.landing-shape');
    if (!shapes.length) return;
    let ticking = false;

    window.addEventListener('scroll', function () {
        if (ticking) return;
        ticking = true;
        window.requestAnimationFrame(function () {
            shapes.forEach(function (shape, index) {
                const speed = index === 0 ? 0.5 : 0.3;
                shape.style.transform = 'translateY(' + (window.scrollY * speed) + 'px)';
            });
            ticking = false;
        });
    });
})();
