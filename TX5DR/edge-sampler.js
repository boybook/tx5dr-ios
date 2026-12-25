// Reports the colors at the page's edges, so the app can continue them under the
// status bar and the home indicator. Runs in its own content world: the page
// can neither see it nor send messages in its name.
(() => {
  const handler = window.webkit.messageHandlers.edges;
  const viewport = document.querySelector('meta[name=viewport]');
  // A page made for the whole screen keeps its controls clear of the safe area itself.
  const fillsWindow = /viewport-fit\s*=\s*cover/.test(viewport?.content ?? '');
  handler.postMessage({ fillsWindow });

  const MIN_RUN = 24; // CSS px; anything narrower is a control touching the edge, not a surface.

  // Computed colors come as oklch(), color-mix() results and more. Painting the
  // layers on a canvas handles all of them and blends exactly like the page does.
  const context = Object.assign(document.createElement('canvas'), { width: 1, height: 1 }).getContext('2d', { willReadFrequently: true });
  const alphas = new Map(), blends = new Map();
  function remember(cache, key, compute) {
    if (!cache.has(key)) {
      if (cache.size > 500) cache.clear();
      context.clearRect(0, 0, 1, 1);
      cache.set(key, compute());
    }
    return cache.get(key);
  }
  function paint(color, opacity) {
    context.globalAlpha = opacity;
    context.fillStyle = '#0000';
    context.fillStyle = color;
    context.fillRect(0, 0, 1, 1);
  }
  const alphaOf = (color) => remember(alphas, color, () => { paint(color, 1); return context.getImageData(0, 0, 1, 1).data[3]; });

  function opacityOf(element) {
    let value = 1;
    for (let node = element; node; node = node.parentElement) value *= Number(getComputedStyle(node).opacity);
    return Math.round(value * 100) / 100;
  }

  // An open menu or dialog makes the rest of the page inert, which hides it from
  // elementsFromPoint although it is still painted. This finds it by its boxes.
  function inertElementsAt(doc, x, y) {
    // The painted elements under the point, front to back, among siblings and their descendants.
    const walk = (siblings) => {
      const visible = [];
      for (const element of siblings) {
        const style = getComputedStyle(element);
        if (style.display === 'none' || style.opacity === '0') continue;
        visible.push({ element, style, order: Number(style.zIndex) || 0 });
      }
      // Later siblings paint over earlier ones of the same level.
      visible.reverse().sort((a, b) => b.order - a.order);
      const found = [];
      for (const { element, style } of visible) {
        // A wrapper without a box of its own, or whose children are all taken out of the flow, only passes them on.
        const box = element.getBoundingClientRect();
        const isWrapper = style.display === 'contents' || box.width === 0 || box.height === 0;
        if (!isWrapper && (x < box.left || x >= box.right || y < box.top || y >= box.bottom)) continue;
        // Everything is collected: a transparent layer, such as a menu's backdrop, shows what is below it.
        found.push(...walk(element.children));
        if (!isWrapper && style.visibility === 'visible') found.push(element);
      }
      return found;
    };
    return walk([...doc.querySelectorAll('[inert]')].filter(element => !element.parentElement?.closest('[inert]')));
  }

  function elementsAt(doc, x, y) {
    const found = doc.elementsFromPoint(x, y);
    const inert = inertElementsAt(doc, x, y);
    if (!inert.length) return found;
    const base = found.findIndex(element => element === doc.body || element === doc.documentElement);
    return base < 0 ? found.concat(inert) : [...found.slice(0, base), ...inert, ...found.slice(base)];
  }

  // The backgrounds under a point from front to back, down to the first opaque one.
  function layersAt(doc, x, y) {
    const layers = [];
    // Returns true once nothing further down can be seen.
    const add = (color, opacity) => {
      const alpha = alphaOf(color);
      if (alpha > 0 && opacity > 0) layers.push([color, opacity]);
      return alpha === 255 && opacity === 1;
    };
    for (const element of elementsAt(doc, x, y)) {
      if (element.tagName === 'IFRAME') {
        let inner = null;
        try { inner = element.contentDocument; } catch { /* another origin */ }
        const opacity = opacityOf(element);
        if (inner?.body && opacity === 1) {
          const box = element.getBoundingClientRect();
          return layers.concat(layersAt(inner, Math.max(0, x - box.left), Math.max(0, y - box.top)));
        }
      }
      if (add(getComputedStyle(element).backgroundColor, opacityOf(element))) return layers;
    }
    // A body background covers the whole canvas, even where the body itself ends.
    if (doc.body && add(getComputedStyle(doc.body).backgroundColor, 1)) return layers;
    const scheme = getComputedStyle(doc.documentElement).colorScheme;
    const dark = scheme.includes('dark') && (!scheme.includes('light') || matchMedia('(prefers-color-scheme: dark)').matches);
    add(dark ? '#000' : '#fff', 1);
    return layers;
  }

  function colorAt(doc, x, y) {
    const layers = layersAt(doc, x, y);
    return remember(blends, layers.join('|'), () => {
      for (const [color, opacity] of layers.reverse()) paint(color, opacity);
      return [...context.getImageData(0, 0, 1, 1).data.slice(0, 3)];
    });
  }

  const same = (a, b) => a.every((value, i) => Math.abs(value - b[i]) <= 2);

  // Splits a horizontal edge into runs of one color, finding each boundary to the pixel.
  function horizontal(y) {
    const width = innerWidth;
    const at = (pixel) => colorAt(document, pixel + 0.5, y);
    const step = Math.max(MIN_RUN, Math.floor(width / 16));
    let runs = [];
    let from = 0;
    let color = at(0);
    for (let previous = 0; previous < width - 1;) {
      const pixel = Math.min(previous + step, width - 1);
      const next = at(pixel);
      if (!same(color, next)) {
        let low = previous, high = pixel; // low has the old color, high does not
        while (high - low > 1) {
          const middle = (low + high) >> 1;
          if (same(at(middle), color)) low = middle; else high = middle;
        }
        runs.push({ from, to: high, color });
        from = high;
        color = next;
      }
      previous = pixel;
    }
    runs.push({ from, to: width, color });

    // Drop narrow runs and join neighbors of one color.
    if (runs.some(run => run.to - run.from >= MIN_RUN)) runs = runs.filter(run => run.to - run.from >= MIN_RUN);
    const joined = [];
    for (const run of runs) {
      if (joined.length && same(joined.at(-1).color, run.color)) continue;
      if (joined.length) joined.at(-1).to = run.from;
      joined.push(run);
    }
    return joined.map((run, i) => ({ end: i === joined.length - 1 ? 1 : run.to / width, color: run.color }));
  }

  // What is behind the status bar on a page that fills the window. The page knows
  // best: images and canvases cannot be sampled.
  function top() {
    const declared = fillsWindow && document.querySelector('meta[name=theme-color]')?.content;
    if (!declared) return horizontal(1);
    return [{ end: 1, color: remember(blends, 'theme ' + declared, () => { paint(declared, 1); return [...context.getImageData(0, 0, 1, 1).data.slice(0, 3)]; }) }];
  }

  function vertical(x) {
    const counts = new Map();
    for (let i = 0; i < 9; i++) {
      const key = colorAt(document, x, (innerHeight * (i + 0.5)) / 9).join();
      counts.set(key, (counts.get(key) ?? 0) + 1);
    }
    return [...counts].sort((a, b) => b[1] - a[1])[0][0].split(',').map(Number);
  }

  let last = '';
  function sample() {
    if (!document.body || !innerWidth || !innerHeight || document.hidden) return;
    const edges = { top: top(), bottom: horizontal(innerHeight - 2), left: vertical(1), right: vertical(innerWidth - 2) };
    const text = JSON.stringify(edges);
    if (text === last) return;
    last = text;
    handler.postMessage(edges);
  }

  // The decode list and the meters change all the time, so sampling is rate limited.
  // The trailing sample always sees the final state.
  let timer = 0;
  const schedule = () => { timer ||= setTimeout(() => { timer = 0; sample(); }, 200); };
  new MutationObserver(schedule).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ['class', 'style', 'hidden', 'inert', 'data-theme', 'content'] });
  for (const type of ['transitionend', 'animationend', 'scroll', 'load', 'pointerup']) document.addEventListener(type, schedule, { capture: true, passive: true });
  for (const type of ['load', 'resize', 'pageshow']) addEventListener(type, () => { last = type === 'pageshow' ? '' : last; schedule(); });
  document.addEventListener('visibilitychange', schedule);
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', schedule);
  schedule();

  // iOS zooms into inputs with small text and stays zoomed, which breaks a full-screen layout.
  if (viewport && !viewport.content.includes('maximum-scale')) viewport.content += ', maximum-scale=1';
})();
