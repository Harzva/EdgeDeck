(() => {
  'use strict';

  const prefersReducedMotion = () =>
    window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  const DATA = window.EDGEDECK_SKINS_DATA || {
    builtinSkins: [],
    bundledSkins: [],
    triEdgeSets: [],
  };

  const ALL_SKINS = [...DATA.bundledSkins, ...DATA.builtinSkins];
  const SKIN_BY_ID = Object.fromEntries(ALL_SKINS.map((s) => [s.id, s]));

  const DEFAULT_SET_ID = 'jujutsu-domain';

  const state = {
    openEdge: 'none', // 'none' | 'left' | 'right'
    topState: 'compact', // 'compact' | 'peek' | 'expanded'
    venomEnabled: true,
    surface: 'cards', // 'cards' | 'hairline'
    activeSetId: DEFAULT_SET_ID,
    edgeSkins: {
      left: 'gojo-infinite-void',
      right: 'sukuna-malevolent-shrine',
      top: 'megumi-ten-shadows',
    },
    skinApplyToken: 0,
    tourActive: false,
    tourTimers: [],
    stagedFiles: ['v0.9.1-发布说明.md', '截屏-0941.png'],
    activeShotTag: 'all',
    galleryFilter: 'featured',
  };

  const elTopIsland = document.getElementById('ed-top-island');
  const elLeftDock = document.getElementById('ed-left-dock');
  const elRightDeck = document.getElementById('ed-right-deck');
  const elVenomLeft = document.getElementById('ed-venom-left');
  const elVenomRight = document.getElementById('ed-venom-right');
  const elTourCursor = document.getElementById('ed-tour-cursor');
  const elTourPill = document.getElementById('ed-tour-pill');
  const elTourPillText = document.getElementById('ed-tour-pill-text');
  const elStageIslandText = document.getElementById('stage-mini-island-text');

  function fmt(n) {
    return Number(n.toFixed(1));
  }

  /* ========================================================================
     1. Single-Ownership Auto-Tour Cancellation (Zero Pointer Conflict)
     ======================================================================== */

  function cancelTour(hidePill = true) {
    if (!state.tourActive && state.tourTimers.length === 0) return;
    state.tourActive = false;
    state.tourTimers.forEach((id) => clearTimeout(id));
    state.tourTimers = [];
    if (elTourCursor) {
      elTourCursor.classList.remove('is-visible', 'is-clicking');
    }
    if (hidePill && elTourPill) {
      elTourPill.classList.remove('is-visible');
    }
    if (elVenomLeft) elVenomLeft.classList.remove('is-active-hint');
    if (elVenomRight) elVenomRight.classList.remove('is-active-hint');
  }

  function scheduleTour(delayMs, fn) {
    const id = setTimeout(() => {
      if (!state.tourActive) return;
      fn();
    }, delayMs);
    state.tourTimers.push(id);
  }

  function showTourCaption(text) {
    if (!elTourPill || !elTourPillText) return;
    elTourPillText.textContent = text;
    elTourPill.classList.add('is-visible');
  }

  function moveTourCursor(xPx, yPx, click = false) {
    if (!elTourCursor) return;
    const pos = `translate3d(${Math.round(xPx)}px, ${Math.round(yPx)}px, 0)`;
    elTourCursor.style.setProperty('--cursor-pos', pos);
    elTourCursor.style.transform = pos;
    elTourCursor.classList.add('is-visible');
    elTourCursor.classList.toggle('is-clicking', click);
  }

  /* ========================================================================
     2. Perimeter Venom SVG Bezier Engine (Left & Right Real Viewport Bezels)
     ======================================================================== */

  function renderVenomBezel(sensorEl, edge, normY, amplitude) {
    if (!sensorEl) return;
    const fill = sensorEl.querySelector('.ed-venom-fill');
    const rim = sensorEl.querySelector('.ed-venom-rim');
    if (!fill || !rim) return;

    const h = 290;
    const w = 44;
    const cy = Math.max(58, Math.min(h - 58, normY * h));
    const spread = 76;
    const y0 = Math.max(0, cy - spread);
    const y1 = Math.min(h, cy + spread);
    const amp = state.venomEnabled ? amplitude : Math.min(6, amplitude * 0.25);

    let curve;
    if (edge === 'left') {
      curve = `M 0 ${fmt(y0)} C 0 ${fmt(cy - spread * 0.48)} ${fmt(amp)} ${fmt(cy - spread * 0.30)} ${fmt(amp)} ${fmt(cy)} C ${fmt(amp)} ${fmt(cy + spread * 0.30)} 0 ${fmt(cy + spread * 0.48)} 0 ${fmt(y1)}`;
      fill.setAttribute('d', `${curve} Z`);
    } else {
      const peakX = w - amp;
      curve = `M ${w} ${fmt(y0)} C ${w} ${fmt(cy - spread * 0.48)} ${fmt(peakX)} ${fmt(cy - spread * 0.30)} ${fmt(peakX)} ${fmt(cy)} C ${fmt(peakX)} ${fmt(cy + spread * 0.30)} ${w} ${fmt(cy + spread * 0.48)} ${w} ${fmt(y1)}`;
      fill.setAttribute('d', `${curve} Z`);
    }
    rim.setAttribute('d', curve);
  }

  function resetVenomResting() {
    renderVenomBezel(elVenomLeft, 'left', 0.5, state.venomEnabled ? 15 : 5);
    renderVenomBezel(elVenomRight, 'right', 0.5, state.venomEnabled ? 15 : 5);
  }

  function setVenomEnabled(enabled, announce = true) {
    state.venomEnabled = !!enabled;
    document.body.classList.toggle('venom-off', !state.venomEnabled);
    resetVenomResting();
    document.querySelectorAll('[data-ed-venom-toggle]').forEach((btn) => {
      btn.classList.toggle('is-venom-on', state.venomEnabled);
      btn.setAttribute('aria-pressed', state.venomEnabled ? 'true' : 'false');
      const label = btn.querySelector('.hud-venom-txt');
      if (label) label.textContent = state.venomEnabled ? '毒液模式 ON' : '毒液模式 OFF';
    });
    const islandVenomPill = document.getElementById('ed-island-venom-pill');
    if (islandVenomPill) {
      islandVenomPill.textContent = state.venomEnabled ? 'Venom ON' : '静默边';
    }
    if (announce) {
      toastDrawer(state.venomEnabled ? '已开启全周毒液磁吸（120Hz 液态牵引）' : '已关闭毒液特效 · 0 显存残留');
    }
  }

  /* ========================================================================
     3. Tri-Edge Drawers & Compact Top Dynamic Island State Machine
     ======================================================================== */

  function syncHudButtons() {
    document.querySelectorAll('[data-ed-open]').forEach((btn) => {
      const target = btn.dataset.edOpen;
      const active =
        (target === 'left' && state.openEdge === 'left') ||
        (target === 'right' && state.openEdge === 'right') ||
        (target === 'top' && state.topState !== 'compact');
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });
  }

  function setOpenEdge(nextEdge, { fromUser = false } = {}) {
    if (fromUser) cancelTour(true);
    state.openEdge = nextEdge;
    if (elLeftDock) elLeftDock.classList.toggle('is-open', nextEdge === 'left');
    if (elRightDeck) elRightDeck.classList.toggle('is-open', nextEdge === 'right');
    if (elVenomLeft) elVenomLeft.classList.toggle('is-hidden', nextEdge === 'left');
    if (elVenomRight) elVenomRight.classList.toggle('is-hidden', nextEdge === 'right');
    syncHudButtons();
  }

  function setTopIslandState(nextState, { fromUser = false } = {}) {
    if (fromUser) cancelTour(true);
    if (!['compact', 'peek', 'expanded'].includes(nextState)) return;
    state.topState = nextState;
    if (elTopIsland) {
      elTopIsland.dataset.state = nextState;
      elTopIsland.setAttribute('aria-expanded', nextState !== 'compact' ? 'true' : 'false');
    }
    syncHudButtons();
  }

  function setSurface(nextSurface) {
    if (!['cards', 'hairline'].includes(nextSurface)) return;
    state.surface = nextSurface;
    if (elRightDeck) elRightDeck.dataset.surface = nextSurface;
    document.querySelectorAll('[data-ed-surface]').forEach((btn) => {
      const active = btn.dataset.edSurface === nextSurface;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });
    toastDrawer(nextSurface === 'hairline' ? '右侧甲板已切换：极简三线框' : '右侧甲板已切换：卡片容器');
  }

  function toastDrawer(message) {
    const tRight = document.getElementById('ed-right-toast');
    const tLeft = document.getElementById('ed-left-toast');
    if (tRight) tRight.textContent = message;
    if (tLeft) tLeft.textContent = message;
  }

  /* ========================================================================
     4. Race-Safe Zero-CLS Skin & Tri-Edge Character Set Applier
     ======================================================================== */

  function applyEdgeSkin(edge, skinId) {
    const skin = SKIN_BY_ID[skinId] || SKIN_BY_ID.obsidian || ALL_SKINS[0];
    if (!skin) return;
    state.edgeSkins[edge] = skin.id;

    const root = document.documentElement;
    root.style.setProperty(`--ed-${edge}-accent`, skin.accentHex);
    root.style.setProperty(`--ed-${edge}-base`, skin.baseHex);
    if (edge === 'top') {
      root.style.setProperty('--ed-top-accent-2', skin.accentSecondaryHex || skin.accentHex);
    }

    const bgValue = skin.image ? `url("${skin.image}")` : 'none';
    if (edge === 'top' && elTopIsland) {
      const bg = elTopIsland.querySelector('.ed-island-bg');
      const avatar = elTopIsland.querySelector('.ed-island-avatar');
      const title = document.getElementById('ed-island-title');
      if (bg) bg.style.backgroundImage = bgValue;
      if (avatar) {
        avatar.style.backgroundImage = bgValue;
        avatar.style.backgroundColor = skin.baseHex;
      }
      if (title) title.textContent = skin.name;
      if (elStageIslandText) elStageIslandText.textContent = skin.name;
    } else if (edge === 'left' && elLeftDock) {
      elLeftDock.dataset.theme = skin.isDark ? 'dark' : 'light';
      elLeftDock.style.setProperty('--ed-drawer-base', skin.baseHex);
      elLeftDock.style.setProperty('--ed-drawer-accent', skin.accentHex);
      const bg = elLeftDock.querySelector('.ed-drawer-skin-bg');
      const label = document.getElementById('ed-left-skin-tag');
      if (bg) bg.style.backgroundImage = bgValue;
      if (label) label.textContent = skin.name;
    } else if (edge === 'right' && elRightDeck) {
      elRightDeck.dataset.theme = skin.isDark ? 'dark' : 'light';
      elRightDeck.style.setProperty('--ed-drawer-base', skin.baseHex);
      elRightDeck.style.setProperty('--ed-drawer-accent', skin.accentHex);
      const bg = elRightDeck.querySelector('.ed-drawer-skin-bg');
      const label = document.getElementById('ed-right-skin-tag');
      if (bg) bg.style.backgroundImage = bgValue;
      if (label) label.textContent = skin.name;
    }
  }

  function applyTriEdgeSet(setId, { previewPulse = false } = {}) {
    const found = DATA.triEdgeSets.find((s) => s.setId === setId);
    if (!found) return;
    state.skinApplyToken += 1;
    state.activeSetId = setId;
    applyEdgeSkin('left', found.edges.left);
    applyEdgeSkin('right', found.edges.right);
    applyEdgeSkin('top', found.edges.top);

    document.querySelectorAll('[data-tri-set]').forEach((btn) => {
      const active = btn.dataset.triSet === setId;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });

    renderActiveSetTrio(found);

    if (previewPulse && elTopIsland) {
      elTopIsland.classList.add('is-drop-pulse');
      setTopIslandState('peek', { fromUser: true });
      setTimeout(() => {
        elTopIsland.classList.remove('is-drop-pulse');
        if (state.topState === 'peek') setTopIslandState('compact');
      }, 1500);
    }
  }

  function applySingleSkinAllEdges(skinId) {
    state.skinApplyToken += 1;
    applyEdgeSkin('left', skinId);
    applyEdgeSkin('right', skinId);
    applyEdgeSkin('top', skinId);
    const skin = SKIN_BY_ID[skinId];
    if (skin && skin.surface) {
      setSurface(skin.surface);
    }
    toastDrawer(`已将三边切换为：${skin ? skin.name : skinId}`);
    setOpenEdge('right', { fromUser: true });
  }

  /* ========================================================================
     5. Swivora-Style Intro Choreography: Left -> Right -> Top Island -> Venom
     ======================================================================== */

  function runIntroTour() {
    if (prefersReducedMotion()) return;
    cancelTour(false);
    state.tourActive = true;
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const isNarrow = vw < 900;

    setOpenEdge('none');
    setTopIslandState('compact');

    // Step 1: Left Edge -> Venom bulge -> Open Left AI Dock
    scheduleTour(650, () => {
      showTourCaption('1/4 左缘体验 · 悬停液态磁吸，弹出 AI 智能体与多账号扩展坞');
      moveTourCursor(18, vh * 0.5, false);
      renderVenomBezel(elVenomLeft, 'left', 0.5, 34);
      if (elVenomLeft) elVenomLeft.classList.add('is-active-hint');
    });

    scheduleTour(1150, () => {
      moveTourCursor(18, vh * 0.5, true);
      setOpenEdge('left');
    });

    // Step 2: Retract Left -> Move Right -> Open Right Bento Deck
    scheduleTour(2650, () => {
      setOpenEdge('none');
      showTourCaption('2/4 右缘体验 · 呼出 Bento 小组件与 18 款免编译插件甲板');
      moveTourCursor(vw - 18, vh * 0.5, false);
      renderVenomBezel(elVenomRight, 'right', 0.5, 34);
      if (elVenomRight) elVenomRight.classList.add('is-active-hint');
    });

    scheduleTour(3150, () => {
      moveTourCursor(vw - 18, vh * 0.5, true);
      setOpenEdge('right');
    });

    // Step 3: Retract Right -> Move Top -> Expand Compact Dynamic Island
    scheduleTour(4650, () => {
      setOpenEdge('none');
      showTourCaption('3/4 顶缘灵动岛 · 平时仅 316×38px 贴顶克制，悬停展开角色皮肤与空投');
      moveTourCursor(vw * 0.5, 22, false);
      setTopIslandState('peek');
    });

    scheduleTour(5350, () => {
      moveTourCursor(vw * 0.5, 42, true);
      if (!isNarrow) setTopIslandState('expanded');
    });

    // Step 4: Collapse Top back to Compact + Dual Venom Pulse + Finish
    scheduleTour(6750, () => {
      setTopIslandState('compact');
      showTourCaption('4/4 全周毒液已就绪 · 鼠标靠近左/右/顶边缘随时像真机一样交互');
      moveTourCursor(vw * 0.5, vh * 0.42, false);
      renderVenomBezel(elVenomLeft, 'left', 0.44, 28);
      renderVenomBezel(elVenomRight, 'right', 0.56, 28);
    });

    scheduleTour(7800, () => {
      resetVenomResting();
      cancelTour(true);
    });
  }

  /* ========================================================================
     6. Render Staged Files, 10 Tri-Edge Sets & 52-Skin Wall
     ======================================================================== */

  function renderStagedFiles() {
    const list = document.getElementById('ed-island-staged-list');
    const countBadge = document.getElementById('ed-island-drop-count');
    if (countBadge) countBadge.textContent = `${state.stagedFiles.length} 暂存`;
    if (!list) return;
    list.textContent = '';
    state.stagedFiles.slice(0, 3).forEach((name) => {
      const chip = document.createElement('span');
      chip.className = 'ed-staged-chip';
      const dot = document.createElement('i');
      dot.className = 'ed-staged-dot';
      const txt = document.createElement('span');
      txt.textContent = name;
      chip.append(dot, txt);
      list.appendChild(chip);
    });
  }

  function dropFileToIsland(filename) {
    if (!state.stagedFiles.includes(filename)) {
      state.stagedFiles.unshift(filename);
    }
    renderStagedFiles();
    if (elTopIsland) {
      elTopIsland.classList.add('is-drop-pulse');
      setTimeout(() => elTopIsland.classList.remove('is-drop-pulse'), 900);
    }
    setTopIslandState('expanded', { fromUser: true });
    toastDrawer(`已空投「${filename}」到顶缘灵动岛暂存带`);
  }

  function renderActiveSetTrio(setObj) {
    const title = document.getElementById('active-set-title');
    const sub = document.getElementById('active-set-sub');
    const trio = document.getElementById('active-set-trio');
    if (title) title.textContent = `当前三边联名：${setObj.setName}`;
    if (sub) sub.textContent = '左、右、顶三边自动匹配同宇宙角色立绘与毒液霓虹色，点击任意卡片即可立即弹出对应边缘体验';
    if (!trio) return;

    trio.textContent = '';
    const defs = [
      { edge: 'left', label: '左缘 · AI 扩展坞', id: setObj.edges.left },
      { edge: 'top', label: '顶缘 · 贴顶灵动岛', id: setObj.edges.top },
      { edge: 'right', label: '右缘 · Bento 小组件', id: setObj.edges.right },
    ];
    defs.forEach((item) => {
      const skin = SKIN_BY_ID[item.id];
      if (!skin) return;
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'trio-edge-card';
      btn.style.backgroundColor = skin.baseHex;
      if (skin.image) btn.style.backgroundImage = `url("${skin.image}")`;

      const ov = document.createElement('div');
      ov.className = 'trio-edge-overlay';
      const badge = document.createElement('span');
      badge.className = 'trio-edge-badge';
      badge.style.borderColor = skin.accentHex;
      badge.textContent = item.label;
      const name = document.createElement('span');
      name.className = 'trio-edge-name';
      name.textContent = skin.name;
      ov.append(badge, name);
      btn.appendChild(ov);

      btn.addEventListener('click', () => {
        if (item.edge === 'top') {
          setTopIslandState('expanded', { fromUser: true });
        } else {
          setOpenEdge(item.edge, { fromUser: true });
        }
      });
      trio.appendChild(btn);
    });
  }

  function renderSkinsGallery() {
    const setsBar = document.getElementById('tri-sets-bar');
    if (setsBar && setsBar.children.length === 0) {
      DATA.triEdgeSets.forEach((s) => {
        const btn = document.createElement('button');
        btn.type = 'button';
        btn.className = `tri-set-pill${s.setId === state.activeSetId ? ' is-active' : ''}`;
        btn.dataset.triSet = s.setId;
        btn.setAttribute('aria-pressed', s.setId === state.activeSetId ? 'true' : 'false');

        const sw = document.createElement('span');
        sw.className = 'tri-set-swatches';
        ['left', 'top', 'right'].forEach((edge) => {
          const dot = document.createElement('i');
          const sk = SKIN_BY_ID[s.edges[edge]];
          dot.style.background = sk ? sk.accentHex : '#6E9BFF';
          sw.appendChild(dot);
        });

        const txt = document.createElement('span');
        txt.textContent = s.setName;
        btn.append(sw, txt);
        btn.addEventListener('click', () => applyTriEdgeSet(s.setId, { previewPulse: true }));
        setsBar.appendChild(btn);
      });
    }

    const wall = document.getElementById('skins-wall-grid');
    if (!wall) return;
    wall.textContent = '';

    let items = [];
    if (state.galleryFilter === 'builtin') {
      items = DATA.builtinSkins;
    } else if (state.galleryFilter === 'all') {
      items = [...DATA.bundledSkins, ...DATA.builtinSkins];
    } else {
      const FEATURED_IDS = [
        'gojo-infinite-void',
        'sukuna-malevolent-shrine',
        'ninja-gale-spiral',
        'sasuke-susanoo-thunder',
        'kakashi-chidori-mist',
        'nezha-lotus-flame',
        'aobing-ice-dragon',
        'eva-unit01-berserk',
        'eva-unit02-asuka-red',
        'wisteria-moon-blade',
        'deepseek-whale',
        'botstudio-moss',
      ];
      items = FEATURED_IDS.map((id) => SKIN_BY_ID[id]).filter(Boolean);
    }

    items.forEach((skin) => {
      const card = document.createElement('button');
      card.type = 'button';
      card.className = 'skin-wall-card';
      card.dataset.light = skin.isDark ? 'false' : 'true';
      card.style.background = skin.baseHex;
      card.title = `点击实时换装：${skin.name}`;

      if (skin.image) {
        const img = document.createElement('img');
        img.src = skin.image;
        img.alt = skin.name;
        img.loading = 'lazy';
        img.decoding = 'async';
        card.appendChild(img);
      } else {
        const fill = document.createElement('div');
        fill.className = 'skin-wall-swatch-fill';
        fill.style.background = `radial-gradient(80% 70% at 30% 25%, ${skin.accentHex}55 0%, transparent 65%), linear-gradient(160deg, ${skin.baseHex} 0%, ${skin.surfaceHex} 100%)`;
        card.appendChild(fill);
      }

      const cap = document.createElement('div');
      cap.className = 'skin-wall-caption';
      const strong = document.createElement('strong');
      strong.textContent = skin.name;
      const span = document.createElement('span');
      span.textContent = skin.subtitle || (skin.surface === 'hairline' ? '极简三线框' : '卡片容器');
      cap.append(strong, span);
      card.appendChild(cap);

      card.addEventListener('click', () => applySingleSkinAllEdges(skin.id));
      wall.appendChild(card);
    });
  }

  /* ========================================================================
     7. Bind Real-Desktop Pointer & Keyboard Interactions
     ======================================================================== */

  function bindInteractions() {
    // Real-time cursor-following Perimeter Venom on Left & Right viewport bezels
    let rafPending = false;
    let lastMouseX = window.innerWidth / 2;
    let lastMouseY = window.innerHeight / 2;

    window.addEventListener('pointermove', (e) => {
      if (state.tourActive) return;
      lastMouseX = e.clientX;
      lastMouseY = e.clientY;
      if (rafPending) return;
      rafPending = true;
      requestAnimationFrame(() => {
        rafPending = false;
        if (!state.venomEnabled || state.tourActive) return;
        const vw = window.innerWidth;
        const prox = 150;

        if (state.openEdge !== 'left' && elVenomLeft) {
          const distL = Math.max(0, lastMouseX);
          if (distL < prox) {
            const rect = elVenomLeft.getBoundingClientRect();
            const ny = (lastMouseY - rect.top) / Math.max(1, rect.height);
            const strength = 1 - distL / prox;
            renderVenomBezel(elVenomLeft, 'left', ny, 15 + strength * 23);
          } else {
            renderVenomBezel(elVenomLeft, 'left', 0.5, 15);
          }
        }

        if (state.openEdge !== 'right' && elVenomRight) {
          const distR = Math.max(0, vw - lastMouseX);
          if (distR < prox) {
            const rect = elVenomRight.getBoundingClientRect();
            const ny = (lastMouseY - rect.top) / Math.max(1, rect.height);
            const strength = 1 - distR / prox;
            renderVenomBezel(elVenomRight, 'right', ny, 15 + strength * 23);
          } else {
            renderVenomBezel(elVenomRight, 'right', 0.5, 15);
          }
        }
      });
    }, { passive: true });

    // Any real click immediately yields control from auto-tour to user
    window.addEventListener('pointerdown', (e) => {
      if (state.tourActive) cancelTour(true);
      const insideDrawer =
        (elLeftDock && elLeftDock.contains(e.target)) ||
        (elRightDeck && elRightDeck.contains(e.target)) ||
        (elTopIsland && elTopIsland.contains(e.target)) ||
        e.target.closest('.ed-desktop-hud') ||
        e.target.closest('.ed-venom-sensor') ||
        e.target.closest('[data-ed-open]') ||
        e.target.closest('.trio-edge-card') ||
        e.target.closest('.skin-wall-card');
      if (!insideDrawer) {
        if (state.openEdge !== 'none') setOpenEdge('none');
        if (state.topState !== 'compact') setTopIslandState('compact');
      }
    });

    // Left & Right Venom Edge Triggers (hover-peek on desktop + click toggle)
    let hoverOpenTimer = null;
    if (elVenomLeft) {
      elVenomLeft.addEventListener('pointerenter', () => {
        cancelTour(true);
        clearTimeout(hoverOpenTimer);
        hoverOpenTimer = setTimeout(() => setOpenEdge('left', { fromUser: true }), 140);
      });
      elVenomLeft.addEventListener('pointerleave', () => clearTimeout(hoverOpenTimer));
      elVenomLeft.addEventListener('click', (e) => {
        e.stopPropagation();
        clearTimeout(hoverOpenTimer);
        setOpenEdge(state.openEdge === 'left' ? 'none' : 'left', { fromUser: true });
      });
    }

    if (elVenomRight) {
      elVenomRight.addEventListener('pointerenter', () => {
        cancelTour(true);
        clearTimeout(hoverOpenTimer);
        hoverOpenTimer = setTimeout(() => setOpenEdge('right', { fromUser: true }), 140);
      });
      elVenomRight.addEventListener('pointerleave', () => clearTimeout(hoverOpenTimer));
      elVenomRight.addEventListener('click', (e) => {
        e.stopPropagation();
        clearTimeout(hoverOpenTimer);
        setOpenEdge(state.openEdge === 'right' ? 'none' : 'right', { fromUser: true });
      });
    }

    // Top Dynamic Island: Hover -> Peek, Click -> Expanded, Leave -> Compact (when Peek)
    if (elTopIsland) {
      elTopIsland.addEventListener('pointerenter', () => {
        cancelTour(true);
        if (state.topState === 'compact') {
          setTopIslandState('peek', { fromUser: true });
        }
      });
      elTopIsland.addEventListener('pointerleave', () => {
        if (state.topState === 'peek') {
          setTopIslandState('compact');
        }
      });
      elTopIsland.addEventListener('click', (e) => {
        if (e.target.closest('button')) return;
        setTopIslandState(state.topState === 'expanded' ? 'compact' : 'expanded', { fromUser: true });
      });
    }

    const collapseIslandBtn = document.getElementById('ed-island-collapse-btn');
    if (collapseIslandBtn) {
      collapseIslandBtn.addEventListener('click', (e) => {
        e.stopPropagation();
        setTopIslandState('compact', { fromUser: true });
      });
    }

    const islandDropBtn = document.getElementById('ed-island-drop-btn');
    if (islandDropBtn) {
      islandDropBtn.addEventListener('click', (e) => {
        e.stopPropagation();
        dropFileToIsland(`架构草图-${String(Math.floor(Math.random() * 90) + 10)}.png`);
      });
    }

    document.querySelectorAll('[data-island-send]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const target = btn.dataset.islandSend;
        showTourCaption(`AppDropRelay：已将 ${state.stagedFiles[0] || '暂存文件'} 直传至 ${target}`);
        setTimeout(() => {
          if (!state.tourActive && elTourPill) elTourPill.classList.remove('is-visible');
        }, 2200);
      });
    });

    // Floating HUD & Hero / What's-New interactive trigger buttons
    document.querySelectorAll('[data-ed-open]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const edge = btn.dataset.edOpen;
        if (edge === 'top') {
          setOpenEdge('none', { fromUser: true });
          setTopIslandState(state.topState === 'expanded' ? 'compact' : 'expanded', { fromUser: true });
        } else {
          setTopIslandState('compact', { fromUser: true });
          setOpenEdge(state.openEdge === edge ? 'none' : edge, { fromUser: true });
        }
      });
    });

    document.querySelectorAll('[data-ed-close-drawer]').forEach((btn) => {
      btn.addEventListener('click', () => setOpenEdge('none', { fromUser: true }));
    });

    document.querySelectorAll('[data-ed-venom-toggle]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        cancelTour(true);
        setVenomEnabled(!state.venomEnabled, true);
      });
    });

    document.querySelectorAll('[data-ed-replay-tour]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        runIntroTour();
      });
    });

    document.querySelectorAll('[data-ed-surface]').forEach((btn) => {
      btn.addEventListener('click', () => setSurface(btn.dataset.edSurface));
    });

    // Left Dock interactive apps, screenshot tags & drop-to-island
    document.querySelectorAll('[data-ed-launch-app]').forEach((btn) => {
      btn.addEventListener('click', () => {
        toastDrawer(`已唤起 ${btn.dataset.edLaunchApp} · 零权限直达`);
      });
    });

    document.querySelectorAll('[data-ed-drop-file]').forEach((btn) => {
      btn.addEventListener('click', () => {
        dropFileToIsland(btn.dataset.edDropFile);
      });
    });

    document.querySelectorAll('[data-ed-shot-tag]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const tag = btn.dataset.edShotTag;
        state.activeShotTag = tag;
        document.querySelectorAll('[data-ed-shot-tag]').forEach((b) => {
          b.classList.toggle('is-active', b === btn);
        });
        toastDrawer(`截图架已按「${btn.textContent}」筛选`);
      });
    });

    // Right Deck interactive Bento tiles & Quick Capture
    document.querySelectorAll('[data-ed-bento]').forEach((btn) => {
      btn.addEventListener('click', () => {
        toastDrawer(btn.dataset.edBento);
      });
    });

    const rightCaptureForm = document.getElementById('ed-right-capture-form');
    const rightCaptureInput = document.getElementById('ed-right-capture-input');
    if (rightCaptureForm && rightCaptureInput) {
      rightCaptureForm.addEventListener('submit', (e) => {
        e.preventDefault();
        const val = rightCaptureInput.value.trim();
        if (!val) return;
        dropFileToIsland(val.slice(0, 18));
        rightCaptureInput.value = '';
      });
    }

    // Skins gallery filter tabs
    document.querySelectorAll('[data-skins-filter]').forEach((btn) => {
      btn.addEventListener('click', () => {
        state.galleryFilter = btn.dataset.skinsFilter || 'featured';
        document.querySelectorAll('[data-skins-filter]').forEach((b) => {
          b.classList.toggle('is-active', b === btn);
          b.setAttribute('aria-selected', b === btn ? 'true' : 'false');
        });
        renderSkinsGallery();
      });
    });

    // Keyboard shortcuts: Esc closes drawers/island, Ctrl+Opt+E toggles right deck
    window.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') {
        cancelTour(true);
        setOpenEdge('none');
        setTopIslandState('compact');
      } else if (e.ctrlKey && e.altKey && e.code === 'KeyE') {
        e.preventDefault();
        setOpenEdge(state.openEdge === 'right' ? 'none' : 'right', { fromUser: true });
      }
    });
  }

  function init() {
    renderStagedFiles();
    renderSkinsGallery();
    applyTriEdgeSet(DEFAULT_SET_ID, { previewPulse: false });
    setVenomEnabled(true, false);
    bindInteractions();

    window.EdgeDeckLive = {
      openEdge: (edge) => setOpenEdge(edge, { fromUser: true }),
      setTopIslandState: (s) => setTopIslandState(s, { fromUser: true }),
      toggleVenom: () => setVenomEnabled(!state.venomEnabled, true),
      setSurface,
      applyTriEdgeSet: (id) => applyTriEdgeSet(id, { previewPulse: true }),
      applySingleSkin: applySingleSkinAllEdges,
      replayTour: runIntroTour,
    };

    runIntroTour();
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
