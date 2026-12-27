// Offers the page the station part of the desktop bridge (version 1, see
// docs/decisions/desktop-remote-station.md in the main repository), so that the
// Web UI shows its own way back to the station list. A station page treats this
// app like a desktop window of a remote station and feature-detects the rest.
(() => {
  if (window.electronAPI) return;
  const call = (command) => window.webkit.messageHandlers.stations.postMessage(command);
  const session = location.protocol === 'http:' && location.hostname === '127.0.0.1'
    && (location.pathname === '/' || location.pathname === '/index.html');
  window.electronAPI = Object.freeze({
    bridge: Object.freeze({ version: 1, kind: 'remote', capabilities: Object.freeze(session ? ['stations', 'stationSession'] : ['stations']) }),
    stations: Object.freeze({
      openManager: () => call('openManager'),
      getCurrent: () => call('getCurrent'),
      ...(session && {
        async sessionChanged(event) {
          if (!['signedIn', 'signedOut', 'invalidated'].includes(event)) throw new Error('Unsupported event');
          if ((event === 'signedIn') !== !!localStorage.getItem('tx5dr_jwt')) throw new Error('Session changed');
          // Keep the once-only marker until the host has retired the injection script.
          const marker = localStorage.getItem('tx5dr_shell_sign_in');
          const reply = await call(event);
          if (marker && localStorage.getItem('tx5dr_shell_sign_in') === marker) {
            localStorage.removeItem('tx5dr_shell_sign_in');
          }
          return reply;
        },
      }),
    }),
  });
  // The Web UI makes room for a Mac window's buttons, which it recognizes by the
  // platform, and every iPhone's user agent mentions "Mac OS X".
  Object.defineProperty(navigator, 'userAgentData', { value: Object.freeze({ platform: 'iOS', mobile: true, brands: [] }), configurable: true });
})();
