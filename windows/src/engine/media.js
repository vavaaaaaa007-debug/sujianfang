// 取素材的某一帧：视频跳到那一刻、图片读进来（导出和预览出图用，要精确到帧）
(function () {
  function create(urlOf) {
    const vids = new Map(), imgs = new Map();
    function video(file) {
      let o = vids.get(file);
      if (o) { vids.delete(file); vids.set(file, o); return o; }   // 最近用过的排到后面
      const v = document.createElement('video');
      v.muted = true; v.preload = 'auto'; v.crossOrigin = 'anonymous'; v.playsInline = true;
      o = { v, ready: null };
      o.ready = (async () => {
        const u = await urlOf(file); if (!u) return false;
        return new Promise(res => { v.onloadeddata = () => res(true); v.onerror = () => res(false); v.src = u; });
      })();
      vids.set(file, o);
      // 同时开着的视频不超过 10 个
      while (vids.size > 10) { const [k, x] = vids.entries().next().value; vids.delete(k); x.v.removeAttribute('src'); x.v.load(); }
      return o;
    }
    async function seek(file, t) {
      const o = video(file);
      if (!(await o.ready)) return null;
      const v = o.v;
      const d = Number.isFinite(v.duration) ? v.duration : t + 1;
      t = Math.max(0, Math.min(t, d - 0.001));
      if (Math.abs(v.currentTime - t) < 0.0005 && v.readyState >= 2 && !v.seeking) return v;
      await new Promise(res => {
        let fin = false;
        const done = () => { if (fin) return; fin = true; v.removeEventListener('seeked', done); clearTimeout(to); res(); };
        const to = setTimeout(done, 4000);
        v.addEventListener('seeked', done);
        v.currentTime = t;
      });
      return v;
    }
    function image(file) {
      if (!imgs.has(file)) {
        imgs.set(file, (async () => {
          const u = await urlOf(file); if (!u) return null;
          const im = new Image(); im.crossOrigin = 'anonymous';
          return new Promise(res => { im.onload = () => res(im); im.onerror = () => res(null); im.src = u; });
        })());
      }
      return imgs.get(file);
    }
    /** 准备好这一帧要的所有素材，返回 frame(file) → 能画的东西 */
    async function gather(list) {
      const got = new Map();
      for (const n of list) {
        if (got.has(n.file)) continue;
        got.set(n.file, n.kind === 'image' ? await image(n.file) : await seek(n.file, n.t));
      }
      return file => got.get(file) || null;
    }
    function clear() {
      for (const o of vids.values()) { o.v.removeAttribute('src'); o.v.load(); }
      vids.clear(); imgs.clear();
    }
    return { seek, image, gather, clear };
  }
  window.AQRMedia = { create };
})();
