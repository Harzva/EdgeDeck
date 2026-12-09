(() => {
  const data = window.EDGEDECK_SKINS_DATA || { bundledSkins: [], triEdgeSets: [] };
  const bundledSkins = data.bundledSkins || [];
  const triEdgeSets = data.triEdgeSets || [];
  const skinById = new Map(bundledSkins.map((s) => [s.id, s]));

  const body = document.body;
  const root = document.documentElement;
  const topIsland = document.getElementById("top-island");
  const panelLeft = document.getElementById("panel-left");
  const panelRight = document.getElementById("panel-right");
  const macStage = document.getElementById("mac-stage");
  const toastEl = document.getElementById("toast");

  const state = {
    setIndex: 0,
    leftOpen: false,
    rightOpen: false,
    islandState: "compact",
    venomOn: true,
    introTimers: [],
    introDone: false,
    accent: "#6366f1",
  };

  let toastTimer = null;
  function showToast(msg) {
    if (!toastEl || !msg) return;
    toastEl.textContent = msg;
    toastEl.classList.add("is-show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("is-show"), 1600);
  }

  function setLeftOpen(open) {
    state.leftOpen = open;
    panelLeft.classList.toggle("is-open", open);
    panelLeft.setAttribute("aria-hidden", String(!open));
    panelLeft.inert = !open;
    body.classList.toggle("left-open", open);
    syncStageEdge();
  }

  function setRightOpen(open) {
    state.rightOpen = open;
    panelRight.classList.toggle("is-open", open);
    panelRight.setAttribute("aria-hidden", String(!open));
    panelRight.inert = !open;
    body.classList.toggle("right-open", open);
    syncStageEdge();
  }

  function setIslandState(next) {
    state.islandState = next;
    topIsland.dataset.state = next;
    const pop = document.getElementById("island-pop");
    const expanded = document.getElementById("island-expanded");
    if (pop) {
      const hidden = next === "compact";
      pop.setAttribute("aria-hidden", String(hidden));
      pop.inert = hidden;
    }
    if (expanded) {
      const expHidden = next !== "expanded";
      expanded.setAttribute("aria-hidden", String(expHidden));
      expanded.inert = expHidden;
    }
    syncStageEdge();
  }

  function syncStageEdge() {
    if (!macStage) return;
    if (state.islandState !== "compact") macStage.dataset.activeEdge = "top";
    else macStage.dataset.activeEdge = "idle";
  }

  let stagePulseTimer = null;
  function flashStageRim() {
    if (!macStage || window.matchMedia("(prefers-reduced-motion: reduce)").matches) return;
    macStage.classList.add("is-pulsing");
    clearTimeout(stagePulseTimer);
    stagePulseTimer = setTimeout(() => macStage.classList.remove("is-pulsing"), 650);
  }

  function setVenom(enabled, announce = false) {
    state.venomOn = enabled;
    body.classList.toggle("venom-active", enabled);
    const btn = document.getElementById("island-venom-btn");
    if (btn) {
      btn.classList.toggle("is-active", enabled);
      btn.setAttribute("aria-pressed", String(enabled));
    }
    if (enabled) {
      venom.pulseAll();
      if (announce) flashStageRim();
    }
    if (announce) showToast(enabled ? "已开启全周边缘磁吸" : "已关闭边缘磁吸");
  }

  function shortName(name) {
    if (!name) return "";
    const parts = name.split("·");
    return (parts[1] || parts[0]).trim();
  }

  function applySingleArtwork(skin) {
    if (!skin) return;
    state.accent = skin.accentHex || "#6366f1";
    root.style.setProperty("--accent", state.accent);
    if (skin.accentSecondaryHex) root.style.setProperty("--accent-2", skin.accentSecondaryHex);
    const bgUrl = `url("${skin.image}")`;
    ["left-skin-bg", "right-skin-bg", "island-skin-bg"].forEach((id) => {
      const el = document.getElementById(id);
      if (el) el.style.backgroundImage = bgUrl;
    });
    ["stage-left-art", "stage-right-art", "stage-top-art"].forEach((id) => {
      const el = document.getElementById(id);
      if (el) el.src = skin.image;
    });
    const setNameEl = document.getElementById("island-set-name");
    if (setNameEl) setNameEl.textContent = shortName(skin.name);
    venom.pulseAll();
    flashStageRim();
    showToast(`已切换皮肤：${shortName(skin.name)}`);
  }

  function applyTriEdgeSet(index, announce = false) {
    if (!triEdgeSets.length) return;
    state.setIndex = ((index % triEdgeSets.length) + triEdgeSets.length) % triEdgeSets.length;
    const set = triEdgeSets[state.setIndex];
    const leftSkin = skinById.get(set.edges.left) || bundledSkins[0];
    const rightSkin = skinById.get(set.edges.right) || bundledSkins[1];
    const topSkin = skinById.get(set.edges.top) || bundledSkins[2];

    state.accent = (topSkin && topSkin.accentHex) || (leftSkin && leftSkin.accentHex) || "#6366f1";
    root.style.setProperty("--accent", state.accent);
    if (rightSkin && rightSkin.accentHex) root.style.setProperty("--accent-2", rightSkin.accentHex);

    const setBg = (id, skin) => { const el = document.getElementById(id); if (el && skin) el.style.backgroundImage = `url("${skin.image}")`; };
    const setSrc = (id, skin) => { const el = document.getElementById(id); if (el && skin) el.src = skin.image; };
    const setTxt = (id, text) => { const el = document.getElementById(id); if (el) el.textContent = text; };

    setBg("left-skin-bg", leftSkin);
    setBg("right-skin-bg", rightSkin);
    setBg("island-skin-bg", topSkin);
    setTxt("island-set-name", set.setName);

    setSrc("stage-left-art", leftSkin);
    setSrc("stage-right-art", rightSkin);
    setSrc("stage-top-art", topSkin);

    setSrc("trip-left-img", leftSkin);
    setSrc("trip-top-img", topSkin);
    setSrc("trip-right-img", rightSkin);
    if (leftSkin) setTxt("trip-left-name", shortName(leftSkin.name));
    if (topSkin) setTxt("trip-top-name", shortName(topSkin.name));
    if (rightSkin) setTxt("trip-right-name", shortName(rightSkin.name));

    document.querySelectorAll(".set-pill").forEach((el, idx) => {
      el.classList.toggle("is-active", idx === state.setIndex);
      el.setAttribute("aria-selected", String(idx === state.setIndex));
    });

    if (announce) {
      venom.pulseAll();
      flashStageRim();
      showToast(`三边同步换装：${set.setName}`);
    }
  }

  function buildSkinsGallery() {
    const rail = document.getElementById("set-rail");
    if (rail && triEdgeSets.length) {
      rail.innerHTML = triEdgeSets
        .map((set, idx) => `<button type="button" class="set-pill${idx === 0 ? " is-active" : ""}" role="tab" aria-selected="${idx === 0}" data-set-idx="${idx}">${set.setName}</button>`)
        .join("");

      rail.addEventListener("click", (e) => {
        const btn = e.target.closest("[data-set-idx]");
        if (!btn) return;
        cancelIntro();
        applyTriEdgeSet(Number(btn.dataset.setIdx), true);
      });
    }

    const rowA = document.getElementById("marquee-row-a");
    const rowB = document.getElementById("marquee-row-b");
    if (rowA && rowB && bundledSkins.length) {
      const half = Math.ceil(bundledSkins.length / 2);
      const renderOne = (s, isClone) => {
        const label = shortName(s.name);
        const cloneAttrs = isClone ? ' aria-hidden="true" tabindex="-1"' : ` aria-label="${label}"`;
        return `<button type="button" class="skin-thumb" data-skin-id="${s.id}" data-label="${label}" title="${s.name}"${cloneAttrs}><img src="${s.image}" alt="${isClone ? "" : label}" loading="lazy" /></button>`;
      };
      const renderTiles = (list) => list.map((s) => renderOne(s, false)).concat(list.map((s) => renderOne(s, true))).join("");

      rowA.innerHTML = renderTiles(bundledSkins.slice(0, half));
      rowB.innerHTML = renderTiles(bundledSkins.slice(half));

      const onThumbClick = (e) => {
        const btn = e.target.closest("[data-skin-id]");
        if (!btn) return;
        cancelIntro();
        applySingleArtwork(skinById.get(btn.dataset.skinId));
      };
      rowA.addEventListener("click", onThumbClick);
      rowB.addEventListener("click", onThumbClick);

      const skinsSection = document.getElementById("skins");
      if (skinsSection && "IntersectionObserver" in window) {
        const io = new IntersectionObserver(
          (entries) => {
            entries.forEach((entry) => skinsSection.classList.toggle("is-inview", entry.isIntersecting));
          },
          { rootMargin: "120px 0px" }
        );
        io.observe(skinsSection);
      } else if (skinsSection) {
        skinsSection.classList.add("is-inview");
      }
    }

    const triptych = document.getElementById("skin-triptych");
    if (triptych) {
      triptych.addEventListener("click", (e) => {
        const card = e.target.closest("[data-edge-role]");
        if (!card) return;
        cancelIntro();
        const role = card.dataset.edgeRole;
        if (role === "left") setLeftOpen(true);
        else if (role === "right") setRightOpen(true);
        else if (role === "top") setIslandState("expanded");
      });
    }
  }

  const venom = (() => {
    const canvas = document.getElementById("venom-canvas");
    const ctx = canvas ? canvas.getContext("2d") : null;
    let width = window.innerWidth;
    let height = window.innerHeight;
    let dpr = Math.min(window.devicePixelRatio || 1, 2);
    let rafId = 0;

    const edges = {
      left: { amp: 0, targetAmp: 0, pos: height * 0.5, targetPos: height * 0.5 },
      right: { amp: 0, targetAmp: 0, pos: height * 0.5, targetPos: height * 0.5 },
      top: { amp: 0, targetAmp: 0, pos: width * 0.5, targetPos: width * 0.5 },
    };
    const pulseTimers = { left: null, right: null, top: null };
    const isReduced = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;

    function resize() {
      if (!canvas || !ctx) return;
      width = window.innerWidth;
      height = window.innerHeight;
      dpr = Math.min(window.devicePixelRatio || 1, 2);
      canvas.width = Math.round(width * dpr);
      canvas.height = Math.round(height * dpr);
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    }

    function wake() {
      if (!rafId && canvas && ctx && !isReduced()) rafId = requestAnimationFrame(render);
    }

    function drawSideBulge(side, e) {
      if (e.amp < 0.35) return;
      const spread = 94 + e.amp * 1.4;
      const y = e.pos;
      const depth = e.amp;
      ctx.save();
      ctx.beginPath();
      if (side === "left") {
        ctx.moveTo(0, y - spread);
        ctx.bezierCurveTo(0, y - spread * 0.42, depth, y - spread * 0.34, depth, y);
        ctx.bezierCurveTo(depth, y + spread * 0.34, 0, y + spread * 0.42, 0, y + spread);
      } else {
        ctx.moveTo(width, y - spread);
        ctx.bezierCurveTo(width, y - spread * 0.42, width - depth, y - spread * 0.34, width - depth, y);
        ctx.bezierCurveTo(width - depth, y + spread * 0.34, width, y + spread * 0.42, width, y + spread);
      }
      ctx.closePath();
      ctx.fillStyle = "#07070a";
      ctx.fill();
      ctx.lineWidth = 1.6;
      ctx.strokeStyle = state.accent;
      ctx.globalAlpha = Math.min(0.85, depth / 24);
      ctx.stroke();
      ctx.restore();
    }

    function drawTopBulge(e) {
      if (e.amp < 0.35) return;
      const spread = 110 + e.amp * 1.5;
      const x = e.pos;
      const depth = e.amp;
      ctx.save();
      ctx.beginPath();
      ctx.moveTo(x - spread, 0);
      ctx.bezierCurveTo(x - spread * 0.42, 0, x - spread * 0.34, depth, x, depth);
      ctx.bezierCurveTo(x + spread * 0.34, depth, x + spread * 0.42, 0, x + spread, 0);
      ctx.closePath();
      ctx.fillStyle = "#07070a";
      ctx.fill();
      ctx.lineWidth = 1.6;
      ctx.strokeStyle = state.accent;
      ctx.globalAlpha = Math.min(0.85, depth / 22);
      ctx.stroke();
      ctx.restore();
    }

    function render() {
      rafId = 0;
      if (!ctx) return;
      ctx.clearRect(0, 0, width, height);

      let active = false;
      for (const key of ["left", "right", "top"]) {
        const e = edges[key];
        e.amp += (e.targetAmp - e.amp) * 0.18;
        e.pos += (e.targetPos - e.pos) * 0.22;
        if (Math.abs(e.targetAmp - e.amp) > 0.15 || e.amp > 0.35) active = true;
        else e.amp = 0;
      }

      if (state.venomOn && !isReduced()) {
        if (!state.leftOpen) drawSideBulge("left", edges.left);
        if (!state.rightOpen) drawSideBulge("right", edges.right);
        if (state.islandState === "compact") drawTopBulge(edges.top);
      }

      if (active) rafId = requestAnimationFrame(render);
    }

    function onPointerMove(ev) {
      if (!state.venomOn || width < 720 || isReduced()) return;
      const threshold = 135;
      const x = ev.clientX;
      const y = ev.clientY;

      if (x < threshold && !state.leftOpen) {
        clearTimeout(pulseTimers.left);
        pulseTimers.left = null;
        const r = 1 - x / threshold;
        edges.left.targetAmp = r * r * 34;
        edges.left.targetPos = Math.max(96, Math.min(height - 96, y));
        wake();
      } else if (edges.left.targetAmp !== 0 && !pulseTimers.left) {
        edges.left.targetAmp = 0;
        wake();
      }

      if (width - x < threshold && !state.rightOpen) {
        clearTimeout(pulseTimers.right);
        pulseTimers.right = null;
        const r = 1 - (width - x) / threshold;
        edges.right.targetAmp = r * r * 34;
        edges.right.targetPos = Math.max(96, Math.min(height - 96, y));
        wake();
      } else if (edges.right.targetAmp !== 0 && !pulseTimers.right) {
        edges.right.targetAmp = 0;
        wake();
      }

      if (y < 92 && x > width * 0.22 && x < width * 0.78 && state.islandState === "compact") {
        clearTimeout(pulseTimers.top);
        pulseTimers.top = null;
        const r = 1 - y / 92;
        edges.top.targetAmp = r * r * 22;
        edges.top.targetPos = Math.max(180, Math.min(width - 180, x));
        wake();
      } else if (edges.top.targetAmp !== 0 && !pulseTimers.top) {
        edges.top.targetAmp = 0;
        wake();
      }
    }

    function pulseEdge(key) {
      if (!state.venomOn || width < 720 || isReduced()) return;
      const e = edges[key];
      if (!e) return;
      clearTimeout(pulseTimers[key]);
      e.targetPos = key === "top" ? width * 0.5 : height * 0.5;
      e.targetAmp = key === "top" ? 26 : 36;
      wake();
      pulseTimers[key] = setTimeout(() => {
        pulseTimers[key] = null;
        e.targetAmp = 0;
        wake();
      }, 420);
    }

    function pulseAll() {
      pulseEdge("left");
      pulseEdge("right");
      pulseEdge("top");
    }

    window.addEventListener("resize", resize, { passive: true });
    window.addEventListener("pointermove", onPointerMove, { passive: true });
    window.addEventListener("pointerleave", () => {
      edges.left.targetAmp = 0;
      edges.right.targetAmp = 0;
      edges.top.targetAmp = 0;
      wake();
    }, { passive: true });

    resize();
    return { pulseEdge, pulseAll };
  })();

  function cancelIntro() {
    if (!state.introTimers.length) return;
    state.introTimers.forEach((id) => clearTimeout(id));
    state.introTimers = [];
    state.introDone = true;
  }

  function runIntroChoreography(force = false) {
    cancelIntro();
    const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (!force && (reduceMotion || window.innerWidth < 1080)) return;

    setLeftOpen(false);
    setRightOpen(false);
    setIslandState("compact");

    const schedule = (ms, fn) => state.introTimers.push(setTimeout(fn, ms));
    schedule(260, () => { venom.pulseEdge("left"); setLeftOpen(true); });
    schedule(980, () => setLeftOpen(false));
    schedule(1160, () => { venom.pulseEdge("right"); setRightOpen(true); });
    schedule(1880, () => setRightOpen(false));
    schedule(2040, () => { venom.pulseEdge("top"); setIslandState("peek"); });
    schedule(2760, () => {
      setIslandState("compact");
      state.introDone = true;
      state.introTimers = [];
    });
  }

  function bindEvents() {
    let islandLeaveTimer = null;
    topIsland.addEventListener("mouseenter", () => {
      clearTimeout(islandLeaveTimer);
      cancelIntro();
      if (state.islandState === "compact") setIslandState("peek");
    });
    topIsland.addEventListener("mouseleave", () => {
      islandLeaveTimer = setTimeout(() => {
        if (state.islandState === "peek") setIslandState("compact");
      }, 220);
    });
    topIsland.addEventListener("click", (e) => {
      if (e.target.closest("a, button")) return;
      cancelIntro();
      setIslandState(state.islandState === "expanded" ? "compact" : "expanded");
    });

    const leftHandle = document.getElementById("edge-handle-left");
    const rightHandle = document.getElementById("edge-handle-right");
    if (leftHandle) {
      leftHandle.addEventListener("mouseenter", () => { cancelIntro(); setLeftOpen(true); });
      leftHandle.addEventListener("click", () => { cancelIntro(); setLeftOpen(!state.leftOpen); });
    }
    if (rightHandle) {
      rightHandle.addEventListener("mouseenter", () => { cancelIntro(); setRightOpen(true); });
      rightHandle.addEventListener("click", () => { cancelIntro(); setRightOpen(!state.rightOpen); });
    }

    panelLeft.addEventListener("click", (e) => {
      const tab = e.target.closest("[data-left-tab]");
      if (tab) {
        const key = tab.dataset.leftTab;
        panelLeft.querySelectorAll("[data-left-tab]").forEach((t) => {
          const active = t.dataset.leftTab === key;
          t.classList.toggle("is-active", active);
          t.setAttribute("aria-selected", String(active));
        });
        panelLeft.querySelectorAll("[data-left-pane]").forEach((p) => {
          p.classList.toggle("is-active", p.dataset.leftPane === key);
        });
        return;
      }
      const shot = e.target.closest("[data-shot-pin]");
      if (shot) {
        const pinned = shot.classList.toggle("is-pinned");
        shot.setAttribute("aria-pressed", String(pinned));
        showToast(pinned ? "已置顶该截图" : "已取消置顶");
      }
    });

    panelRight.addEventListener("click", (e) => {
      const surfaceBtn = e.target.closest("[data-right-surface]");
      if (surfaceBtn) {
        const surface = surfaceBtn.dataset.rightSurface;
        panelRight.dataset.surface = surface;
        panelRight.querySelectorAll("[data-right-surface]").forEach((t) => {
          const active = t.dataset.rightSurface === surface;
          t.classList.toggle("is-active", active);
          t.setAttribute("aria-selected", String(active));
        });
        return;
      }
      const chip = e.target.closest("[data-chip-toggle]");
      if (chip) {
        const on = chip.classList.toggle("is-on");
        chip.setAttribute("aria-pressed", String(on));
      }
    });

    const musicToggle = document.getElementById("music-toggle");
    const panelMusic = document.getElementById("panel-music");
    if (musicToggle && panelMusic) {
      musicToggle.addEventListener("click", () => {
        const playing = panelMusic.classList.toggle("is-playing");
        musicToggle.textContent = playing ? "❚❚" : "▶";
        musicToggle.setAttribute("aria-pressed", String(playing));
      });
    }

    document.querySelectorAll("[data-stage-trigger]").forEach((zone) => {
      zone.addEventListener("mouseenter", () => {
        cancelIntro();
        if (macStage) macStage.dataset.activeEdge = zone.dataset.stageTrigger;
      });
      zone.addEventListener("click", () => {
        cancelIntro();
        const edge = zone.dataset.stageTrigger;
        if (edge === "left") setLeftOpen(!state.leftOpen);
        else if (edge === "right") setRightOpen(!state.rightOpen);
        else if (edge === "top") setIslandState(state.islandState === "expanded" ? "compact" : "expanded");
      });
    });
    if (macStage) macStage.addEventListener("mouseleave", syncStageEdge);

    document.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-action]");
      if (!btn) return;
      cancelIntro();
      const action = btn.dataset.action;

      if (action === "toggle-left") setLeftOpen(!state.leftOpen);
      else if (action === "open-left") { venom.pulseEdge("left"); setLeftOpen(true); }
      else if (action === "close-left") setLeftOpen(false);
      else if (action === "toggle-right") setRightOpen(!state.rightOpen);
      else if (action === "open-right") { venom.pulseEdge("right"); setRightOpen(true); }
      else if (action === "close-right") setRightOpen(false);
      else if (action === "peek-island") setIslandState(state.islandState === "compact" ? "expanded" : "compact");
      else if (action === "expand-island") setIslandState(state.islandState === "expanded" ? "peek" : "expanded");
      else if (action === "toggle-venom") setVenom(!state.venomOn, true);
      else if (action === "pulse-venom") { setVenom(true, false); venom.pulseAll(); flashStageRim(); showToast("光标贴近左右顶缘即可感受磁吸"); }
      else if (action === "next-set") applyTriEdgeSet(state.setIndex + 1, true);
      else if (action === "replay-intro") runIntroChoreography(true);
      else if (action === "toast") showToast(btn.dataset.toast);
    });

    const swapTimers = new WeakMap();
    document.addEventListener("click", (e) => {
      const btn = e.target.closest("[data-img-target]");
      if (!btn) return;
      const img = document.getElementById(btn.dataset.imgTarget);
      if (!img) return;
      const nextSrc = btn.dataset.imgSrc;
      const group = btn.parentElement;
      if (group) {
        group.querySelectorAll("[data-img-target]").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("is-active", active);
          b.setAttribute("aria-selected", String(active));
        });
      }
      if (img.getAttribute("src") === nextSrc) return;
      clearTimeout(swapTimers.get(img));
      img.classList.add("is-swapping");
      const tid = setTimeout(() => {
        img.onload = () => img.classList.remove("is-swapping");
        img.src = nextSrc;
        if (img.complete) img.classList.remove("is-swapping");
      }, 110);
      swapTimers.set(img, tid);
    });

    const lightbox = document.getElementById("lightbox");
    const lightboxImg = document.getElementById("lightbox-img");
    const lightboxCloseBtn = lightbox ? lightbox.querySelector(".lightbox-close") : null;
    let lastFocusBeforeLightbox = null;

    const closeLightbox = () => {
      if (!lightbox) return;
      lightbox.classList.remove("is-open");
      lightbox.setAttribute("aria-hidden", "true");
      lightbox.inert = true;
      if (lastFocusBeforeLightbox && typeof lastFocusBeforeLightbox.focus === "function") lastFocusBeforeLightbox.focus();
      lastFocusBeforeLightbox = null;
    };

    document.addEventListener("click", (e) => {
      const shot = e.target.closest("[data-lightbox]");
      if (shot && lightbox && lightboxImg) {
        lastFocusBeforeLightbox = document.activeElement;
        lightboxImg.src = shot.src;
        lightboxImg.alt = shot.alt || "EdgeDeck 预览";
        lightbox.classList.add("is-open");
        lightbox.setAttribute("aria-hidden", "false");
        lightbox.inert = false;
        if (lightboxCloseBtn) lightboxCloseBtn.focus();
        return;
      }
      if (e.target === lightbox || e.target.closest(".lightbox-close")) closeLightbox();
    });

    document.addEventListener("click", (e) => {
      if (e.target.closest("#panel-left, #panel-right, #top-island, [data-action], [data-edge-role], .edge-handle, .mobile-dock, .stage-hot")) return;
      if (state.leftOpen) setLeftOpen(false);
      if (state.rightOpen) setRightOpen(false);
      if (state.islandState === "expanded") setIslandState("compact");
    });

    window.addEventListener("scroll", () => { if (state.introTimers.length) cancelIntro(); }, { passive: true });
    window.addEventListener("pointerdown", () => { if (state.introTimers.length) cancelIntro(); }, { passive: true });
    window.addEventListener("keydown", (e) => {
      if (state.introTimers.length) cancelIntro();
      if (e.key === "Escape") {
        setLeftOpen(false);
        setRightOpen(false);
        setIslandState("compact");
        if (lightbox && lightbox.classList.contains("is-open")) closeLightbox();
      }
    });
  }

  buildSkinsGallery();
  applyTriEdgeSet(0, false);
  setVenom(true, false);
  bindEvents();
  runIntroChoreography(false);
})();
