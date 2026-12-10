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
    leftPinned: false,
    rightOpen: false,
    islandState: "compact",
    venomOn: true,
    preset: "showcase",
    leftFilter: "all",
    leftSearch: "",
    stashCount: 2,
    demoAddCursor: 0,
    pomoSeconds: 25 * 60,
    pomoRunning: false,
    pomoTimer: null,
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
    toastTimer = setTimeout(() => toastEl.classList.remove("is-show"), 1700);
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
    body.classList.toggle("has-island-expanded", next === "expanded");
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

  function updateLeftListView() {
    const listView = document.getElementById("left-list-view");
    const shotsView = document.getElementById("left-shots-view");
    const groupsWrap = document.getElementById("left-groups-wrap");
    const starterEmpty = document.getElementById("left-starter-empty");
    const searchEmpty = document.getElementById("left-search-empty");
    const countEl = document.getElementById("left-item-count");

    const isShots = state.leftFilter === "shots";
    if (listView) listView.hidden = isShots;
    if (shotsView) shotsView.hidden = !isShots;

    if (state.preset === "starter") {
      if (groupsWrap) groupsWrap.hidden = true;
      if (starterEmpty) starterEmpty.hidden = false;
      if (searchEmpty) searchEmpty.hidden = true;
      if (countEl) countEl.textContent = "0";
      return;
    }

    if (groupsWrap) groupsWrap.hidden = false;
    if (starterEmpty) starterEmpty.hidden = true;

    const q = state.leftSearch.trim().toLowerCase();
    let totalVisible = 0;

    panelLeft.querySelectorAll(".real-group").forEach((group) => {
      const groupCat = group.dataset.group;
      let groupVisible = 0;
      group.querySelectorAll(".real-app-row").forEach((row) => {
        const catOk = state.leftFilter === "all" || state.leftFilter === row.dataset.cat;
        const kw = ((row.dataset.kw || "") + " " + row.textContent).toLowerCase();
        const searchOk = !q || kw.includes(q);
        const show = catOk && searchOk;
        row.hidden = !show;
        if (show) groupVisible += 1;
      });
      const showGroup = (state.leftFilter === "all" || state.leftFilter === groupCat) && groupVisible > 0;
      group.hidden = !showGroup;
      const badge = group.querySelector(".real-group-head i");
      if (badge) badge.textContent = String(groupVisible);
      totalVisible += groupVisible;
    });

    if (searchEmpty) searchEmpty.hidden = totalVisible > 0;
    if (countEl) countEl.textContent = String(totalVisible);
  }

  function setPreset(nextPreset, announce = false) {
    state.preset = nextPreset === "starter" ? "starter" : "showcase";
    const isStarter = state.preset === "starter";

    if (panelLeft) {
      panelLeft.dataset.preset = state.preset;
      const leftBadge = panelLeft.querySelector(".example-badge");
      if (leftBadge) leftBadge.textContent = isStarter ? "初始极简" : "官方示例";
    }
    const leftPresetBtn = document.getElementById("left-preset-btn");
    if (leftPresetBtn) leftPresetBtn.textContent = isStarter ? "看官方示例" : "看初始空态";

    if (panelRight) panelRight.dataset.preset = state.preset;
    const rightBadge = document.getElementById("right-preset-badge");
    if (rightBadge) rightBadge.textContent = isStarter ? "初始极简" : "官方示例";
    const rightSwitch = document.getElementById("right-mode-switch");
    if (rightSwitch) rightSwitch.textContent = isStarter ? "官方示例" : "初始极简";

    const rightStarter = document.getElementById("right-starter-empty");
    const rightStack = document.getElementById("right-plugins-stack");
    if (rightStarter) rightStarter.hidden = !isStarter;
    if (rightStack) rightStack.hidden = isStarter;

    if (macStage) macStage.dataset.preset = state.preset;
    const stageTag = document.getElementById("stage-preset-tag");
    if (stageTag) stageTag.textContent = isStarter ? "初始极简" : "官方示例";
    const stageExtras = document.getElementById("stage-right-extras");
    const stageNote = document.getElementById("stage-starter-note");
    if (stageExtras) stageExtras.hidden = isStarter;
    if (stageNote) stageNote.hidden = !isStarter;
    const stageBtn = document.getElementById("stage-preset-btn");
    if (stageBtn) {
      stageBtn.classList.toggle("is-active", isStarter);
      stageBtn.setAttribute("aria-pressed", String(isStarter));
    }

    if (isStarter && state.leftFilter === "shots") {
      setLeftFilter("all");
    } else {
      updateLeftListView();
    }

    if (announce) {
      showToast(isStarter ? "已切换「初始极简」：下载开箱零负担" : "已切换「官方示例」：装满插件后的三边工作台");
    }
  }

  function setLeftFilter(filter) {
    state.leftFilter = filter;
    panelLeft.querySelectorAll("[data-left-filter]").forEach((btn) => {
      const active = btn.dataset.leftFilter === filter;
      btn.classList.toggle("is-active", active);
      btn.setAttribute("aria-selected", String(active));
    });
    updateLeftListView();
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
    ["stage-left-art", "stage-right-art", "stage-top-art", "island-avatar", "stage-top-avatar"].forEach((id) => {
      const el = document.getElementById(id);
      if (el) el.src = skin.image;
    });
    const label = shortName(skin.name);
    const setNameEl = document.getElementById("island-set-name");
    if (setNameEl) setNameEl.textContent = label;
    const compactTitle = document.getElementById("island-compact-title");
    if (compactTitle) compactTitle.textContent = `${label} · 空投`;
    const stageIslandLabel = document.querySelector(".stage-island-label");
    if (stageIslandLabel) stageIslandLabel.textContent = `${label} · 空投`;
    venom.pulseAll();
    flashStageRim();
    showToast(`已切换皮肤：${label}`);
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

    setSrc("island-avatar", topSkin);
    setSrc("stage-top-avatar", topSkin);
    const topTitle = topSkin ? (topSkin.id === "kakashi-chidori-mist" ? "卡卡西 · 空投" : `${shortName(topSkin.name)} · 空投`) : "EdgeDeck · 空投";
    setTxt("island-compact-title", topTitle);
    const stageIslandLabel = document.querySelector(".stage-island-label");
    if (stageIslandLabel) stageIslandLabel.textContent = topTitle;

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
    schedule(1040, () => setLeftOpen(false));
    schedule(1220, () => { venom.pulseEdge("right"); setRightOpen(true); });
    schedule(2000, () => setRightOpen(false));
    schedule(2160, () => { venom.pulseEdge("top"); setIslandState("peek"); });
    schedule(2880, () => {
      setIslandState("compact");
      state.introDone = true;
      state.introTimers = [];
    });
  }

  function addIslandDropDemo() {
    const stashRow = document.getElementById("island-stash-row");
    const addBtn = stashRow ? stashRow.querySelector('[data-action="island-add-drop"]') : null;
    if (!stashRow || !addBtn) return;
    const samples = [
      { tag: "MD", name: "产品思路.md" },
      { tag: "PDF", name: "发布海报.pdf" },
      { tag: "ZIP", name: "图标素材.zip" },
    ];
    const item = samples[(state.stashCount - 2) % samples.length];
    const chip = document.createElement("button");
    chip.type = "button";
    chip.className = "stash-chip";
    chip.dataset.action = "toast";
    chip.dataset.toast = `已复制 ${item.name}`;
    chip.innerHTML = `<i>${item.tag}</i><span>${item.name}</span>`;
    stashRow.insertBefore(chip, addBtn);
    state.stashCount += 1;
    const badge = document.getElementById("island-stash-count");
    if (badge) badge.textContent = `已暂存 ${state.stashCount} 项`;
    showToast(`已暂存至顶岛空投带：${item.name}`);
  }

  function addLeftDemoItem() {
    if (state.preset === "starter") setPreset("showcase", false);
    if (state.leftFilter === "shots") setLeftFilter("all");
    const appGroup = panelLeft.querySelector('.real-group[data-group="app"]');
    if (!appGroup) return;
    const pool = [
      { name: "Codex", path: "/Applications/Codex.app", icon: "./assets/icons/codex.png", kw: "codex ai" },
      { name: "Gemini", path: "/Applications/Gemini.app", icon: "./assets/icons/gemini.png", kw: "gemini ai" },
      { name: "微信", path: "/Applications/WeChat.app", icon: "./assets/icons/weixin.png", kw: "wechat 微信" },
    ];
    const picked = pool[state.demoAddCursor % pool.length];
    state.demoAddCursor += 1;
    const existing = Array.from(appGroup.querySelectorAll(".real-app-row strong")).some((el) => el.textContent === picked.name);
    if (existing) {
      showToast(`${picked.name} 已在左侧工作台`);
      return;
    }
    const row = document.createElement("button");
    row.type = "button";
    row.className = "real-app-row";
    row.dataset.cat = "app";
    row.dataset.kw = picked.kw;
    row.dataset.action = "toast";
    row.dataset.toast = `已启动 ${picked.name}`;
    row.innerHTML = `<span class="app-ico-wrap"><img src="${picked.icon}" alt="" width="30" height="30" /><em class="run-dot" title="运行中"></em></span><span class="app-meta"><strong>${picked.name}</strong><small><i class="run-txt">● 运行中</i> · ${picked.path}</small></span><span class="row-copy" aria-hidden="true">⧉</span>`;
    appGroup.appendChild(row);
    updateLeftListView();
    showToast(`已固定到左侧工作台：${picked.name}`);
  }

  function formatPomo(sec) {
    const m = String(Math.floor(sec / 60)).padStart(2, "0");
    const s = String(sec % 60).padStart(2, "0");
    return `${m}:${s}`;
  }

  function togglePomodoro() {
    const btn = document.getElementById("pomo-toggle");
    if (!btn) return;
    state.pomoRunning = !state.pomoRunning;
    btn.classList.toggle("is-running", state.pomoRunning);
    btn.setAttribute("aria-pressed", String(state.pomoRunning));
    if (state.pomoRunning) {
      btn.textContent = `${formatPomo(state.pomoSeconds)} 暂停`;
      state.pomoTimer = setInterval(() => {
        state.pomoSeconds = state.pomoSeconds > 0 ? state.pomoSeconds - 1 : 25 * 60;
        btn.textContent = `${formatPomo(state.pomoSeconds)} 暂停`;
      }, 1000);
      showToast("番茄专注已开始");
    } else {
      clearInterval(state.pomoTimer);
      state.pomoTimer = null;
      btn.textContent = `${formatPomo(state.pomoSeconds)} 继续`;
      showToast("番茄专注已暂停");
    }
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
    topIsland.addEventListener("focusin", () => {
      clearTimeout(islandLeaveTimer);
      cancelIntro();
      if (state.islandState === "compact") setIslandState("peek");
    });
    topIsland.addEventListener("focusout", (e) => {
      if (!topIsland.contains(e.relatedTarget) && state.islandState === "peek") {
        setIslandState("compact");
      }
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

    const leftSearch = document.getElementById("left-search");
    if (leftSearch) {
      leftSearch.addEventListener("input", () => {
        state.leftSearch = leftSearch.value;
        if (state.leftSearch && state.leftFilter === "shots") setLeftFilter("all");
        else updateLeftListView();
      });
    }

    panelLeft.addEventListener("click", (e) => {
      const filterBtn = e.target.closest("[data-left-filter]");
      if (filterBtn) {
        setLeftFilter(filterBtn.dataset.leftFilter);
        return;
      }
      const pinPanelBtn = e.target.closest('[data-pin-panel="left"]');
      if (pinPanelBtn) {
        state.leftPinned = !state.leftPinned;
        pinPanelBtn.setAttribute("aria-pressed", String(state.leftPinned));
        showToast(state.leftPinned ? "已固定左侧工作台" : "已取消固定");
        return;
      }
      const pinShotBtn = e.target.closest("[data-shot-pin]");
      if (pinShotBtn) {
        e.stopPropagation();
        const card = pinShotBtn.closest("[data-shot-card]");
        if (!card) return;
        const pinned = card.classList.toggle("is-pinned");
        pinShotBtn.setAttribute("aria-pressed", String(pinned));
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
      const focusBtn = e.target.closest("[data-focus-toggle]");
      if (focusBtn) {
        const expanded = focusBtn.classList.toggle("is-open");
        focusBtn.setAttribute("aria-expanded", String(expanded));
        return;
      }
      if (e.target.closest("#pomo-toggle")) {
        togglePomodoro();
        return;
      }
      const tile = e.target.closest("[data-ctrl-tile]");
      if (tile) {
        const on = tile.classList.toggle("is-on");
        tile.setAttribute("aria-pressed", String(on));
        const kind = tile.dataset.ctrlTile;
        const val = tile.querySelector("strong");
        if (val) {
          if (kind === "caffeine") val.textContent = on ? "已开启" : "关闭";
          else if (kind === "hidden") val.textContent = on ? "已显示" : "已隐藏";
          else if (kind === "vpn") val.textContent = on ? "en1 · VPN" : "en1 · 直连";
        }
        showToast(on ? `已开启 ${tile.querySelector("span").textContent}` : `已切换 ${tile.querySelector("span").textContent}`);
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
      else if (action === "island-add-drop") addIslandDropDemo();
      else if (action === "left-add-demo") addLeftDemoItem();
      else if (action === "toggle-preset") setPreset(state.preset === "showcase" ? "starter" : "showcase", true);
      else if (action === "set-preset-showcase") setPreset("showcase", true);
      else if (action === "right-install-demo") {
        if (state.preset === "starter") setPreset("showcase", false);
        if (panelMusic) {
          const showing = panelMusic.hidden;
          panelMusic.hidden = !showing;
          showToast(showing ? "已安装小组件：音乐脉冲" : "已移除音乐脉冲小组件");
        }
      } else if (action === "jump-widgets") {
        setRightOpen(false);
        const sec = document.getElementById("widgets");
        if (sec) sec.scrollIntoView({ behavior: "smooth" });
      } else if (action === "jump-skins") {
        setRightOpen(false);
        const sec = document.getElementById("skins");
        if (sec) sec.scrollIntoView({ behavior: "smooth" });
      } else if (action === "toggle-venom") setVenom(!state.venomOn, true);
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
      if (e.target.closest("#panel-left, #panel-right, #top-island, #lightbox, [data-action], [data-edge-role], .edge-handle, .mobile-dock, .stage-hot")) return;
      if (state.leftOpen && !state.leftPinned) setLeftOpen(false);
      if (state.rightOpen) setRightOpen(false);
      if (state.islandState === "expanded") setIslandState("compact");
    });

    window.addEventListener("scroll", () => { if (state.introTimers.length) cancelIntro(); }, { passive: true });
    window.addEventListener("pointerdown", () => { if (state.introTimers.length) cancelIntro(); }, { passive: true });
    window.addEventListener("keydown", (e) => {
      if (state.introTimers.length) cancelIntro();
      if (e.key !== "Escape") return;
      if (lightbox && lightbox.classList.contains("is-open")) {
        closeLightbox();
        return;
      }
      if (state.islandState !== "compact") {
        setIslandState("compact");
        return;
      }
      const activeEl = document.activeElement;
      if (state.leftOpen && !state.leftPinned) {
        setLeftOpen(false);
        if (panelLeft.contains(activeEl) && leftHandle) leftHandle.focus();
      }
      if (state.rightOpen) {
        setRightOpen(false);
        if (panelRight.contains(activeEl) && rightHandle) rightHandle.focus();
      }
    });
  }

  function bindSkinReel() {
    const video = document.getElementById("skin-demo-video");
    const playBtn = document.getElementById("reel-play-btn");
    const muteBtn = document.getElementById("reel-mute-btn");
    const fsBtn = document.getElementById("reel-fs-btn");
    const titleEl = document.getElementById("reel-clip-title");
    const frame = document.getElementById("skin-reel-frame");
    if (!video || !frame) return;

    const reduceMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    let userPaused = false;

    const syncPlayUI = () => {
      const playing = !video.paused && !video.ended;
      if (playBtn) {
        playBtn.textContent = playing ? "❚❚" : "▶";
        playBtn.setAttribute("aria-pressed", String(playing));
      }
    };

    const togglePlay = () => {
      if (video.paused) {
        userPaused = false;
        video.play().then(syncPlayUI).catch(() => {});
      } else {
        userPaused = true;
        video.pause();
        syncPlayUI();
      }
    };

    video.addEventListener("click", togglePlay);
    if (playBtn) playBtn.addEventListener("click", togglePlay);
    video.addEventListener("play", syncPlayUI);
    video.addEventListener("pause", syncPlayUI);

    if (muteBtn) {
      muteBtn.addEventListener("click", () => {
        video.muted = !video.muted;
        const unmuted = !video.muted;
        muteBtn.classList.toggle("is-unmuted", unmuted);
        muteBtn.setAttribute("aria-pressed", String(unmuted));
        muteBtn.textContent = unmuted ? "静音" : "开声";
        if (unmuted && video.paused) {
          userPaused = false;
          video.play().catch(() => {});
        }
        showToast(unmuted ? "已开启换装演示原声" : "已静音播放");
      });
    }

    if (fsBtn) {
      fsBtn.addEventListener("click", () => {
        if (video.requestFullscreen) video.requestFullscreen().catch(() => {});
        else if (video.webkitEnterFullscreen) video.webkitEnterFullscreen();
      });
    }

    frame.addEventListener("click", (e) => {
      const tab = e.target.closest("[data-video-src]");
      if (!tab) return;
      const nextSrc = tab.dataset.videoSrc;
      frame.querySelectorAll("[data-video-src]").forEach((b) => {
        const on = b === tab;
        b.classList.toggle("is-active", on);
        b.setAttribute("aria-selected", String(on));
      });
      if (titleEl && tab.dataset.videoTitle) titleEl.textContent = tab.dataset.videoTitle;
      if (video.getAttribute("src") !== nextSrc) {
        video.src = nextSrc;
        if (tab.dataset.videoPoster) video.poster = tab.dataset.videoPoster;
        video.load();
      }
      userPaused = false;
      video.play().then(syncPlayUI).catch(() => {});
      showToast(`正在播放：${tab.dataset.videoTitle || "换装演示"}`);
    });

    if ("IntersectionObserver" in window && !reduceMotion()) {
      const io = new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            if (entry.isIntersecting && !userPaused) {
              video.play().then(syncPlayUI).catch(() => {});
            } else if (!entry.isIntersecting && !video.paused) {
              video.pause();
              syncPlayUI();
            }
          });
        },
        { threshold: 0.2 }
      );
      io.observe(frame);
    } else {
      syncPlayUI();
    }
  }

  function bindNativeFeaturePreviews() {
    const preview = document.getElementById("native-layout-preview");
    const swapButton = document.getElementById("native-swap-button");
    const status = document.getElementById("native-swap-status");
    if (preview && swapButton && status) {
      swapButton.addEventListener("click", () => {
        const swapped = preview.dataset.swapped !== "true";
        preview.dataset.swapped = String(swapped);
        swapButton.setAttribute("aria-pressed", String(swapped));
        const left = document.getElementById("native-left-deck");
        const right = document.getElementById("native-right-deck");
        left.querySelector(".native-deck-name").textContent = swapped ? "组件甲板" : "工作台";
        right.querySelector(".native-deck-name").textContent = swapped ? "工作台" : "组件甲板";
        left.querySelector(".native-deck-description").textContent = swapped ? "系统 · 工具" : "应用 · 文件";
        right.querySelector(".native-deck-description").textContent = swapped ? "应用 · 文件" : "系统 · 工具";
        status.textContent = swapped ? "左：组件甲板 · 右：工作台" : "左：工作台 · 右：组件甲板";
      });
    }
    const durations = [...document.querySelectorAll("[data-native-duration]")];
    const durationStatus = document.getElementById("native-duration-status");
    durations.forEach(button => button.addEventListener("click", () => {
      durations.forEach(other => other.setAttribute("aria-pressed", String(other === button)));
      if (durationStatus) durationStatus.textContent = button.dataset.nativeDuration === "自动"
        ? "支持的播放器在确认归零后读取时长，定时停止。"
        : "示意：已选择 " + button.dataset.nativeDuration + " 作为录制上限。";
    }));
    const choices = [...document.querySelectorAll("[data-native-starter]")];
    const count = document.getElementById("native-starter-count");
    const skip = document.getElementById("native-starter-skip");
    const syncCount = () => {
      const selected = choices.filter(choice => choice.checked).length;
      if (count) count.textContent = "已选择 " + selected + " 项";
      if (skip) skip.textContent = selected === 0 ? "全部选择" : "取消全选";
    };
    choices.forEach(choice => choice.addEventListener("change", syncCount));
    if (skip) skip.addEventListener("click", () => {
      const selectAll = choices.every(choice => !choice.checked);
      choices.forEach(choice => { choice.checked = selectAll; });
      syncCount();
    });
    syncCount();
  }

  // Release availability is authoritative on GitHub, never inferred from the
  // source version. Keep the visible fallback if the API is unavailable.
  async function refreshOfficialRelease() {
    const node = document.getElementById("release-status");
    if (!node) return;
    try {
      const response = await fetch("https://api.github.com/repos/Harzva/EdgeDeck/releases/latest", { headers: { Accept: "application/vnd.github+json" } });
      if (!response.ok) return;
      const release = await response.json();
      if (release.draft || release.prerelease || !/^v\d+\.\d+\.\d+$/.test(release.tag_name || "")) return;
      const hasPackage = (release.assets || []).some(asset => /\.(zip|dmg)$/.test(asset.name || ""));
      if (!hasPackage) return;
      const link = document.createElement("a");
      link.href = "https://github.com/Harzva/EdgeDeck/releases/tag/" + encodeURIComponent(release.tag_name);
      link.textContent = release.tag_name;
      const preview = node.dataset.previewVersion;
      const current = release.tag_name.slice(1).split(".").map(Number);
      const target = preview.slice(1).split(".").map(Number);
      let behind = false;
      for (let i=0; i<3; i++) { if (current[i] !== target[i]) { behind = current[i] < target[i]; break; } }
      node.replaceChildren(document.createTextNode("最新正式版 "), link,
        document.createTextNode(behind ? " · 本页新功能为 " + preview + " 预览" : " · 已提供安装包"));
    } catch (_) { /* Offline/rate limited: retain honest fallback. */ }
  }

  bindNativeFeaturePreviews();
  refreshOfficialRelease();
  buildSkinsGallery();
  bindSkinReel();
  applyTriEdgeSet(0, false);
  setPreset("showcase", false);
  setVenom(true, false);
  bindEvents();
  runIntroChoreography(false);
})();
