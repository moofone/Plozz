/* idle-pause.js — make a mock stop animating when nobody is looking. Dependency-free, file:// safe.
 * Pauses CSS animations/transitions, Web Animations and requestAnimationFrame loops after
 * N s without input (default 20, ?idle=<s>, ?idle=0 disables), on window blur / hidden tab,
 * immediately with ?still, or from the start under prefers-reduced-motion.
 * Resumes on pointer/key/scroll/focus input. API: window.__mockIdle = {pause(), resume(), paused}. */
(function () {
	var q = new URLSearchParams(location.search);
	var idleS = q.has('idle') ? parseFloat(q.get('idle')) : 20;
	if (isNaN(idleS)) idleS = 20;
	var still = q.has('still');
	var reduced = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;
	var disabled = idleS === 0 && !still && !reduced;
	var queue = [], nextId = 1, timer = null, style = null;
	var raf = window.requestAnimationFrame.bind(window);
	var caf = window.cancelAnimationFrame.bind(window);
	var api = { paused: false };
	window.__mockIdle = api;

	window.requestAnimationFrame = function (cb) {
		if (!api.paused) return raf(cb);
		var id = -(nextId++);
		queue.push({ id: id, cb: cb });
		return id;
	};
	window.cancelAnimationFrame = function (id) {
		if (id < 0) queue = queue.filter(function (e) { return e.id !== id; });
		else caf(id);
	};

	function anims(fn) {
		try { document.getAnimations().forEach(fn); } catch (e) {}
	}
	api.pause = function () {
		if (api.paused) return;
		api.paused = true;
		clearTimeout(timer);
		style = document.createElement('style');
		style.textContent = '*,*::before,*::after{animation-play-state:paused !important;transition:none !important}';
		(document.head || document.documentElement).appendChild(style);
		anims(function (a) { a.pause(); });
	};
	api.resume = function () {
		if (!api.paused) return;
		api.paused = false;
		if (style) { style.remove(); style = null; }
		anims(function (a) { a.play(); });
		var q2 = queue; queue = [];
		q2.forEach(function (e) { raf(e.cb); });
		arm();
	};
	function arm() {
		clearTimeout(timer);
		if (!disabled && idleS > 0) timer = setTimeout(api.pause, idleS * 1000);
	}
	function onInput() {
		if (still || reduced) return;
		if (api.paused) api.resume(); else arm();
	}
	['pointermove', 'pointerdown', 'keydown', 'wheel', 'scroll', 'touchstart', 'focus']
		.forEach(function (ev) { window.addEventListener(ev, onInput, { passive: true, capture: true }); });
	window.addEventListener('blur', function () { if (!disabled) api.pause(); });
	document.addEventListener('visibilitychange', function () {
		if (document.hidden) { if (!disabled) api.pause(); } else onInput();
	});

	// Wait for the DOM so the style/getAnimations calls have a document to work on.
	function start() {
		if (still || reduced || document.hidden) { if (!(disabled && !still && !reduced)) api.pause(); }
		else arm();
	}
	if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
})();
