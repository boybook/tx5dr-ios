// Offers the page the station part of the desktop bridge (version 1, see
// docs/decisions/desktop-remote-station.md in the main repository), so that the
// Web UI shows its own way back to the station list. A station page treats this
// app like a desktop window of a remote station and feature-detects the rest.
(() => {
  if (window.electronAPI) return;
  const call = (command) => window.webkit.messageHandlers.stations.postMessage(command);
  window.electronAPI = Object.freeze({
    bridge: Object.freeze({ version: 1, kind: 'remote', capabilities: Object.freeze(['stations']) }),
    stations: Object.freeze({
      openManager: () => call('openManager'),
      getCurrent: () => call('getCurrent'),
    }),
  });
  // The Web UI makes room for a Mac window's buttons, which it recognizes by the
  // platform, and every iPhone's user agent mentions "Mac OS X".
  Object.defineProperty(navigator, 'userAgentData', { value: Object.freeze({ platform: 'iOS', mobile: true, brands: [] }), configurable: true });
})();
