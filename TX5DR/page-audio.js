// Keeps a station's audio running where WebKit would leave it silent for good:
// - A JavaScript dialog suspends every AudioContext and does not resume it.
// - A call or Siri interrupts them, and they stay interrupted afterwards.
// Contexts the page paused itself are left alone.
(() => {
  if (typeof AudioContext === 'undefined') return;
  // The suspension by a dialog is only reported some time after the dialog closed.
  const SETTLE_MS = 2000;
  // Dialogs and interruptions affect all frames of the page, so frames of the station share their state.
  let home = window;
  try { if (top.document) home = top; } catch { /* inside another site */ }
  const { contexts, pausedByPage } = (home[Symbol.for('tx5dr.audio')] ??= { contexts: new Set(), pausedByPage: new WeakSet() });

  const NativeAudioContext = AudioContext;
  window.AudioContext = class AudioContext extends NativeAudioContext {
    constructor(options) {
      super(options);
      contexts.add(new WeakRef(this));
    }
    suspend() {
      pausedByPage.add(this);
      return super.suspend();
    }
    resume() {
      pausedByPage.delete(this);
      return super.resume();
    }
  };

  function inState(state) {
    const found = [];
    for (const reference of contexts) {
      const context = reference.deref();
      if (!context || context.state === 'closed') contexts.delete(reference);
      else if (context.state === state) found.push(context);
    }
    return found;
  }

  function resumeIf(context, state) {
    if (context.state === state && !pausedByPage.has(context)) context.resume().catch(() => {});
  }

  function keepRunning(context) {
    const restore = () => resumeIf(context, 'suspended');
    context.addEventListener('statechange', restore);
    setTimeout(restore);
    setTimeout(() => context.removeEventListener('statechange', restore), SETTLE_MS);
  }

  for (const name of ['alert', 'confirm', 'prompt']) {
    const native = window[name].bind(window);
    window[name] = (...args) => {
      const running = inState('running');
      try {
        return native(...args);
      } finally {
        running.forEach(keepRunning);
      }
    };
  }

  // The app sends the event once it is active again. A tap covers interruptions
  // that end while the app stays active.
  const endInterruption = () => inState('interrupted').forEach(context => resumeIf(context, 'interrupted'));
  window.addEventListener('tx5dr-active', endInterruption);
  window.addEventListener('pointerdown', endInterruption, { capture: true, passive: true });
})();
