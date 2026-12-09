(() => {
  'use strict';

  /* ========================================================================
     1. Architectural Bezel-Flow Curve Engine (1:1 with EdgeArchitecturalCurveShape)
     Locked #73 tokens: F = 26px (scaled for mini frames), R = 28px, t = 0.62
     ======================================================================== */

  const CURVE_TENSION = 0.62;
  const DECEL_RATE = 0.992;
  const FLING_SPEED_THRESHOLD = 420;
  const RING_CIRCUMFERENCE = 2 * Math.PI * 23; // r = 23 -> 144.513

  const PANEL_CONFIG = {
    'live-deck': { prefix: 'live', flare: 26, radius: 28 },
    'stage-wing': { prefix: 'stage', flare: 22, radius: 22 },
    'edge-art-wing': { prefix: 'art1', flare: 20, radius: 22 },
    'ext-art-wing': { prefix: 'art2', flare: 20, radius: 22 },
  };

  const SIDE_LABELS = {
    left: '左侧',
    top: '顶部',
    right: '右侧',
  };

  const AI_EXTENSION_PROMPT = [
    '请为 macOS 应用 EdgeDeck 编写一个免编译本地扩展，放入：',
    '~/Library/Application Support/EdgeDeck/Extensions/<id>/',
    '',
    '目录结构：',
    '- manifest.json（声明 id、name、statusAction、actions 白名单）',
    '- actions/run.py（chmod +x，零依赖 Python 3，stdout 输出 JSON 卡片快照：badge/tone/summary/metrics/items）',
    '- panel/index.html（严格 CSP，使用 window.edgedeck.invoke(action, params) 调用动作）',
    '',
    '我的需求：帮我做一个监控本机常用开发服务端口并支持一键重启的 EdgeDeck 小组件。',
  ].join('\n');

  const prefersReducedMotion = () =>
    window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;

  function fmt(n) {
    return Number(n.toFixed(2));
  }

  function buildArchitecturalPaths(side, width, height, flarePref = 26, radiusPref = 28, t = CURVE_TENSION) {
    const w = Math.max(40, width);
    const h = Math.max(40, height);
    const inv = 1 - t;

    let F;
    let R;
    if (side === 'top') {
      F = Math.max(8, Math.min(flarePref, w * 0.18, h * 0.34));
      R = Math.max(10, Math.min(radiusPref, (w - 2 * F) * 0.35, h - F - 4));
    } else {
      F = Math.max(8, Math.min(flarePref, h * 0.18, w * 0.34));
      R = Math.max(10, Math.min(radiusPref, (h - 2 * F) * 0.35, w - F - 4));
    }

    let rim;
    if (side === 'right') {
      rim = [
        `M ${fmt(w)} 0`,
        `C ${fmt(w)} ${fmt(F * t)} ${fmt(w - F * inv)} ${fmt(F)} ${fmt(w - F)} ${fmt(F)}`,
        `L ${fmt(R)} ${fmt(F)}`,
        `C ${fmt(R * inv)} ${fmt(F)} 0 ${fmt(F + R * inv)} 0 ${fmt(F + R)}`,
        `L 0 ${fmt(h - F - R)}`,
        `C 0 ${fmt(h - F - R * inv)} ${fmt(R * inv)} ${fmt(h - F)} ${fmt(R)} ${fmt(h - F)}`,
        `L ${fmt(w - F)} ${fmt(h - F)}`,
        `C ${fmt(w - F * inv)} ${fmt(h - F)} ${fmt(w)} ${fmt(h - F * t)} ${fmt(w)} ${fmt(h)}`,
      ].join(' ');
    } else if (side === 'left') {
      rim = [
        `M 0 0`,
        `C 0 ${fmt(F * t)} ${fmt(F * inv)} ${fmt(F)} ${fmt(F)} ${fmt(F)}`,
        `L ${fmt(w - R)} ${fmt(F)}`,
        `C ${fmt(w - R * inv)} ${fmt(F)} ${fmt(w)} ${fmt(F + R * inv)} ${fmt(w)} ${fmt(F + R)}`,
        `L ${fmt(w)} ${fmt(h - F - R)}`,
        `C ${fmt(w)} ${fmt(h - F - R * inv)} ${fmt(w - R * inv)} ${fmt(h - F)} ${fmt(w - R)} ${fmt(h - F)}`,
        `L ${fmt(F)} ${fmt(h - F)}`,
        `C ${fmt(F * inv)} ${fmt(h - F)} 0 ${fmt(h - F * t)} 0 ${fmt(h)}`,
      ].join(' ');
    } else {
      rim = [
        `M 0 0`,
        `C ${fmt(F * t)} 0 ${fmt(F)} ${fmt(F * inv)} ${fmt(F)} ${fmt(F)}`,
        `L ${fmt(F)} ${fmt(h - R)}`,
        `C ${fmt(F)} ${fmt(h - R * inv)} ${fmt(F + R * inv)} ${fmt(h)} ${fmt(F + R)} ${fmt(h)}`,
        `L ${fmt(w - F - R)} ${fmt(h)}`,
        `C ${fmt(w - F - R * inv)} ${fmt(h)} ${fmt(w - F)} ${fmt(h - R * inv)} ${fmt(w - F)} ${fmt(h - R)}`,
        `L ${fmt(w - F)} ${fmt(F)}`,
        `C ${fmt(w - F)} ${fmt(F * inv)} ${fmt(w - F * t)} 0 ${fmt(w)} 0`,
      ].join(' ');
    }

    return {
      rimPath: rim,
      fillPath: `${rim} Z`,
    };
  }

  function renderPanelGeometry(panelEl) {
    if (!panelEl) return;
    const cfg = PANEL_CONFIG[panelEl.id];
    if (!cfg) return;

    const rect = panelEl.getBoundingClientRect();
    const w = Math.round(rect.width);
    const h = Math.round(rect.height);
    if (w < 20 || h < 20) return;

    const side = panelEl.dataset.side || 'right';
    const isDark = (panelEl.dataset.theme || 'dark') === 'dark';
    const { rimPath, fillPath } = buildArchitecturalPaths(side, w, h, cfg.flare, cfg.radius);

    const svg = panelEl.querySelector('.arch-bg-svg');
    if (svg) {
      svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
      const fillEl = svg.querySelector('.arch-fill');
      const rimEl = svg.querySelector('.arch-rim');
      const outerRimEl = svg.querySelector('.arch-outer-rim');
      if (fillEl) {
        fillEl.setAttribute('d', fillPath);
        fillEl.setAttribute('fill', `url(#${cfg.prefix}${isDark ? 'Obsidian' : 'Porcelain'}Fill)`);
      }
      if (rimEl) {
        rimEl.setAttribute('d', rimPath);
        rimEl.setAttribute('stroke', `url(#${cfg.prefix}${isDark ? 'Dark' : 'Light'}Rim)`);
      }
      if (outerRimEl) {
        outerRimEl.setAttribute('d', rimPath);
      }
    }

    const blurLayer = panelEl.querySelector('.arch-blur-layer');
    if (blurLayer) {
      blurLayer.style.clipPath = `path("${fillPath}")`;
    }
  }

  function refreshAllPanels() {
    Object.keys(PANEL_CONFIG).forEach((id) => {
      renderPanelGeometry(document.getElementById(id));
    });
  }

  /* ========================================================================
     2. Live EdgeDeck State, Theme & Synchronized Stage Wing
     ======================================================================== */

  const liveDeck = document.getElementById('live-deck');
  const stageWing = document.getElementById('stage-wing');
  const edgeArtWing = document.getElementById('edge-art-wing');
  const extArtWing = document.getElementById('ext-art-wing');
  const snapGhost = document.getElementById('snap-ghost');
  const snapGhostLabel = document.getElementById('snap-ghost-label');
  const peekTab = document.getElementById('deck-peek-tab');
  const heroFlingBtn = document.getElementById('hero-fling-top-btn');
  const deckToast = document.getElementById('deck-toast');
  const qsDialog = document.getElementById('quick-search-dialog');

  const SKINS = {
    obsidian: {
      name: '曜石纯黑',
      theme: 'dark',
      top: '#06060A',
      bot: '#0B0B11',
      rim: 'rgba(110,155,255,0.28)',
      accent: '#6E9BFF',
    },
    midnight: {
      name: '午夜深蓝',
      theme: 'dark',
      top: '#081224',
      bot: '#0D1B34',
      rim: 'rgba(124,196,255,0.34)',
      accent: '#7CC4FF',
    },
    graphite: {
      name: '钛金石墨',
      theme: 'dark',
      top: '#17171C',
      bot: '#1F1E24',
      rim: 'rgba(245,184,100,0.32)',
      accent: '#F5B864',
    },
    emerald: {
      name: '幽谷墨绿',
      theme: 'dark',
      top: '#071712',
      bot: '#0C231B',
      rim: 'rgba(52,211,153,0.32)',
      accent: '#34D399',
    },
    amethyst: {
      name: '暮夜紫晶',
      theme: 'dark',
      top: '#130B20',
      bot: '#1D1130',
      rim: 'rgba(192,132,252,0.34)',
      accent: '#C084FC',
    },
    'cyber-neon': {
      name: '赛博霓虹',
      theme: 'dark',
      top: '#060714',
      bot: '#0C0D24',
      rim: 'rgba(34,211,238,0.48)',
      accent: '#22D3EE',
    },
    porcelain: {
      name: '素瓷浅色',
      theme: 'light',
      top: '#FBFBFD',
      bot: '#F3F4F8',
      rim: 'rgba(255,255,255,0.92)',
      accent: '#3B5BFF',
    },
  };

  const state = {
    side: 'right',
    theme: 'dark',
    skin: 'obsidian',
    surface: 'cards',
    footerVisible: false,
    userForceOpen: false,
  };

  let toastTimer = null;

  function showToast(message) {
    if (!deckToast) return;
    deckToast.textContent = message;
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      if (deckToast.textContent === message) {
        deckToast.textContent = '';
      }
    }, 3200);
  }

  function updatePeekAndVisibility() {
    if (!liveDeck || !peekTab) return;
    const isDesktop = window.innerWidth >= 1240;
    if (isDesktop) {
      liveDeck.classList.remove('is-force-open');
      if (state.footerVisible && !state.userForceOpen) {
        liveDeck.classList.add('is-tucked');
        peekTab.hidden = false;
      } else {
        liveDeck.classList.remove('is-tucked');
        peekTab.hidden = true;
      }
    } else {
      liveDeck.classList.remove('is-tucked');
      if (state.userForceOpen) {
        liveDeck.classList.add('is-force-open');
        peekTab.hidden = true;
      } else {
        liveDeck.classList.remove('is-force-open');
        peekTab.hidden = false;
      }
    }
  }

  function animatePanelSpring(el, side) {
    if (!el || prefersReducedMotion() || typeof el.animate !== 'function') return;
    const fromTransform =
      side === 'top'
        ? 'translateX(-50%) translateY(-28px) scale(0.985)'
        : side === 'left'
          ? 'translateX(-28px) scale(0.985)'
          : 'translateX(28px) scale(0.985)';
    const toTransform = side === 'top' ? 'translateX(-50%) translateY(0) scale(1)' : 'translateX(0) scale(1)';
    el.animate(
      [
        { transform: fromTransform, opacity: 0.84 },
        { transform: toTransform, opacity: 1 },
      ],
      { duration: 360, easing: 'cubic-bezier(0.22, 1.12, 0.36, 1)' }
    );
  }

  function setLiveSide(nextSide, opts = {}) {
    if (!['left', 'top', 'right'].includes(nextSide)) return;
    const changed = state.side !== nextSide;
    state.side = nextSide;

    document.body.classList.remove('deck-left', 'deck-top', 'deck-right');
    document.body.classList.add(`deck-${nextSide}`);

    if (liveDeck) {
      liveDeck.dataset.side = nextSide;
      if (opts.ensureVisible) {
        state.userForceOpen = true;
        updatePeekAndVisibility();
      }
    }
    if (stageWing) {
      stageWing.dataset.side = nextSide;
    }

    document.querySelectorAll('[data-dock-btn]').forEach((btn) => {
      const active = btn.dataset.dockBtn === nextSide;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });

    if (heroFlingBtn) {
      const span = heroFlingBtn.querySelector('span');
      if (span) {
        if (nextSide === 'top') {
          span.textContent = '已停靠顶部三栏 · 甩回右侧';
        } else if (nextSide === 'left') {
          span.textContent = '已停靠左侧 · 试着甩到顶部';
        } else {
          span.textContent = '试着把右侧甲板甩到顶部';
        }
      }
    }

    requestAnimationFrame(() => {
      renderPanelGeometry(liveDeck);
      renderPanelGeometry(stageWing);
      if (changed || opts.animate) {
        animatePanelSpring(liveDeck, nextSide);
      }
    });

    if (opts.announce !== false) {
      showToast(`已停靠至屏幕${SIDE_LABELS[nextSide]}`);
    }
  }

  function applySkinGradients(skinKey) {
    const spec = SKINS[skinKey] || SKINS.obsidian;
    Object.values(PANEL_CONFIG).forEach(({ prefix }) => {
      const fillId = `${prefix}${spec.theme === 'dark' ? 'Obsidian' : 'Porcelain'}Fill`;
      const grad = document.getElementById(fillId);
      if (grad) {
        const stops = grad.querySelectorAll('stop');
        if (stops[0]) stops[0].setAttribute('stop-color', spec.top);
        if (stops[1]) stops[1].setAttribute('stop-color', spec.bot);
      }
      const rimId = `${prefix}${spec.theme === 'dark' ? 'Dark' : 'Light'}Rim`;
      const rimGrad = document.getElementById(rimId);
      if (rimGrad && spec.theme === 'dark') {
        const stops = rimGrad.querySelectorAll('stop');
        if (stops[1]) stops[1].setAttribute('stop-color', spec.rim);
      }
    });

    const venomRim = document.getElementById('venom-bezel-rim');
    const venomDot = document.getElementById('venom-bezel-dot');
    if (venomRim) {
      venomRim.style.stroke = spec.accent;
      venomRim.style.filter = `drop-shadow(0 0 6px ${spec.accent})`;
    }
    if (venomDot) {
      venomDot.style.background = `radial-gradient(circle, #FFFFFF 36%, ${spec.accent} 76%, transparent 100%)`;
      venomDot.style.boxShadow = `0 0 12px ${spec.accent}`;
    }
  }

  function setSkin(nextSkin, opts = {}) {
    const spec = SKINS[nextSkin];
    if (!spec) return;
    state.skin = nextSkin;
    state.theme = spec.theme;

    [liveDeck, stageWing, edgeArtWing, extArtWing, qsDialog].forEach((el) => {
      if (!el) return;
      el.dataset.skin = nextSkin;
      el.dataset.theme = spec.theme;
    });

    document.querySelectorAll('[data-skin-btn]').forEach((btn) => {
      const active = btn.dataset.skinBtn === nextSkin;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });

    const skinLabel = document.getElementById('deck-skin-name');
    if (skinLabel) skinLabel.textContent = spec.name;

    applySkinGradients(nextSkin);
    requestAnimationFrame(refreshAllPanels);
    if (opts.announce !== false) {
      showToast(`已切换皮肤：${spec.name}`);
    }
  }

  function setSurface(nextSurface, opts = {}) {
    if (!['cards', 'hairline'].includes(nextSurface)) return;
    state.surface = nextSurface;
    [liveDeck, stageWing].forEach((el) => {
      if (el) el.dataset.surface = nextSurface;
    });
    document.querySelectorAll('[data-surface-btn]').forEach((btn) => {
      const active = btn.dataset.surfaceBtn === nextSurface;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-pressed', active ? 'true' : 'false');
    });
    requestAnimationFrame(refreshAllPanels);
    if (opts.announce !== false) {
      showToast(nextSurface === 'hairline' ? '已切换：极简三线框模式' : '已切换：卡片容器模式');
    }
  }

  function toggleSurface() {
    setSurface(state.surface === 'cards' ? 'hairline' : 'cards');
  }

  function setTheme(nextTheme) {
    if (!['dark', 'light'].includes(nextTheme)) return;
    setSkin(nextTheme === 'light' ? 'porcelain' : (state.skin === 'porcelain' ? 'obsidian' : state.skin));
  }

  function toggleTheme() {
    setSkin(state.theme === 'dark' ? 'porcelain' : 'obsidian');
  }

  /* ========================================================================
     3. Apple Exponential-Decay Momentum Projection & Drag-and-Fling Physics
     project(v, d=0.992) = (v / 1000) * d / (1 - d)
     ======================================================================== */

  function projectMomentum(velocityPxPerSec, decel = DECEL_RATE) {
    return (velocityPxPerSec / 1000) * decel / (1 - decel);
  }

  function resolveFlingEdge(clientX, clientY, vx, vy) {
    const vw = window.innerWidth;
    const vh = window.innerHeight;
    const speed = Math.hypot(vx, vy);

    if (speed >= FLING_SPEED_THRESHOLD) {
      const projX = clientX + projectMomentum(vx);
      const projY = clientY + projectMomentum(vy);
      const dLeft = Math.max(0, projX);
      const dRight = Math.max(0, vw - projX);
      const dTop = Math.max(0, projY);

      if (vy < -260 && dTop <= Math.min(dLeft, dRight) * 1.15) return 'top';
      if (projX < vw * 0.42 && vx < -180) return 'left';
      if (projX > vw * 0.58 && vx > 180) return 'right';
      if (dTop < dLeft && dTop < dRight && projY < vh * 0.48) return 'top';
      return dLeft < dRight ? 'left' : 'right';
    }

    const normTop = clientY / Math.max(1, vh);
    const normX = clientX / Math.max(1, vw);
    if (normTop < 0.24 && normX > 0.22 && normX < 0.78) return 'top';
    return normX < 0.5 ? 'left' : 'right';
  }

  function showSnapGhost(side) {
    if (!snapGhost) return;
    const vw = window.innerWidth;
    const w = side === 'top' ? Math.min(810, vw - 44) : 274;
    const h = side === 'top' ? 214 : 520;

    snapGhost.dataset.side = side;
    if (side === 'top') {
      snapGhost.style.top = '0px';
      snapGhost.style.left = `${Math.round((vw - w) / 2)}px`;
      snapGhost.style.right = 'auto';
    } else if (side === 'left') {
      snapGhost.style.top = '118px';
      snapGhost.style.left = '0px';
      snapGhost.style.right = 'auto';
    } else {
      snapGhost.style.top = '118px';
      snapGhost.style.left = 'auto';
      snapGhost.style.right = '0px';
    }
    snapGhost.style.width = `${w}px`;
    snapGhost.style.height = `${h}px`;

    const svg = snapGhost.querySelector('.snap-ghost-svg');
    const { rimPath, fillPath } = buildArchitecturalPaths(side, w, h, 26, 28);
    if (svg) {
      svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
      svg.querySelector('.snap-ghost-fill').setAttribute('d', fillPath);
      svg.querySelector('.snap-ghost-rim').setAttribute('d', rimPath);
    }
    if (snapGhostLabel) {
      snapGhostLabel.textContent = `松手停靠到${SIDE_LABELS[side]}`;
    }
    snapGhost.classList.add('is-visible');
  }

  function hideSnapGhost() {
    if (snapGhost) snapGhost.classList.remove('is-visible');
  }

  function setupDragFling() {
    const handle = document.getElementById('deck-drag-handle');
    if (!handle || !liveDeck) return;

    let dragging = false;
    let pointerId = null;
    let startX = 0;
    let startY = 0;
    let samples = [];
    let currentCandidate = state.side;

    function computeVelocity() {
      if (samples.length < 2) return { vx: 0, vy: 0 };
      const newest = samples[samples.length - 1];
      const oldest = samples[0];
      const dt = (newest.t - oldest.t) / 1000;
      if (dt < 0.008) return { vx: 0, vy: 0 };
      return {
        vx: (newest.x - oldest.x) / dt,
        vy: (newest.y - oldest.y) / dt,
      };
    }

    handle.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      dragging = true;
      pointerId = e.pointerId;
      startX = e.clientX;
      startY = e.clientY;
      samples = [{ x: e.clientX, y: e.clientY, t: performance.now() }];
      currentCandidate = state.side;
      handle.setPointerCapture(pointerId);
      liveDeck.classList.add('is-dragging');
    });

    handle.addEventListener('pointermove', (e) => {
      if (!dragging || e.pointerId !== pointerId) return;
      const dx = e.clientX - startX;
      const dy = e.clientY - startY;
      const now = performance.now();
      samples.push({ x: e.clientX, y: e.clientY, t: now });
      while (samples.length > 2 && now - samples[0].t > 90) {
        samples.shift();
      }

      if (state.side === 'top') {
        liveDeck.style.transform = `translate3d(calc(-50% + ${dx}px), ${dy}px, 0)`;
      } else {
        liveDeck.style.transform = `translate3d(${dx}px, ${dy}px, 0)`;
      }

      if (Math.hypot(dx, dy) > 14) {
        const { vx, vy } = computeVelocity();
        currentCandidate = resolveFlingEdge(e.clientX, e.clientY, vx, vy);
        showSnapGhost(currentCandidate);
      }
    });

    function finishDrag(e, cancelled) {
      if (!dragging || e.pointerId !== pointerId) return;
      dragging = false;
      liveDeck.classList.remove('is-dragging');
      liveDeck.style.transform = '';
      hideSnapGhost();

      if (!cancelled) {
        const dx = e.clientX - startX;
        const dy = e.clientY - startY;
        if (Math.hypot(dx, dy) > 14) {
          const { vx, vy } = computeVelocity();
          const target = resolveFlingEdge(e.clientX, e.clientY, vx, vy);
          setLiveSide(target, { animate: true });
        }
      }
      pointerId = null;
    }

    handle.addEventListener('pointerup', (e) => finishDrag(e, false));
    handle.addEventListener('pointercancel', (e) => finishDrag(e, true));

    handle.addEventListener('keydown', (e) => {
      if (e.key === 'ArrowLeft') { e.preventDefault(); setLiveSide('left', { animate: true }); }
      if (e.key === 'ArrowUp') { e.preventDefault(); setLiveSide('top', { animate: true }); }
      if (e.key === 'ArrowRight') { e.preventDefault(); setLiveSide('right', { animate: true }); }
    });
  }

  /* ========================================================================
     4. System Pulse Telemetry Rings, Quick Capture & Extension Actions
     ======================================================================== */

  const PULSE_SAMPLES = [
    { cpu: 18, load: '1.4', mem: 54, memSub: '17/32G', disk: 68, diskSub: '342G 剩' },
    { cpu: 26, load: '1.9', mem: 58, memSub: '19/32G', disk: 68, diskSub: '341G 剩' },
    { cpu: 12, load: '1.1', mem: 51, memSub: '16/32G', disk: 69, diskSub: '345G 剩' },
  ];
  let pulseIndex = 0;

  function applyPulseSample(sample) {
    const setRing = (arcId, valId, subId, pct, sub) => {
      const arc = document.getElementById(arcId);
      const val = document.getElementById(valId);
      const subEl = document.getElementById(subId);
      if (arc) {
        const offset = RING_CIRCUMFERENCE * (1 - Math.max(0.03, Math.min(1, pct / 100)));
        arc.style.strokeDashoffset = `${fmt(offset)}`;
      }
      if (val) val.textContent = `${pct}%`;
      if (subEl) subEl.textContent = sub;
    };

    setRing('ring-cpu-arc', 'ring-cpu-val', 'ring-cpu-sub', sample.cpu, `负载 ${sample.load}`);
    setRing('ring-mem-arc', 'ring-mem-val', 'ring-mem-sub', sample.mem, sample.memSub);
    setRing('ring-disk-arc', 'ring-disk-val', 'ring-disk-sub', sample.disk, sample.diskSub);

    const compactMetric = document.getElementById('pulse-compact-metric');
    if (compactMetric) {
      compactMetric.textContent = `${sample.cpu}% · 17 MB`;
    }

    const timeEl = document.getElementById('pulse-time');
    if (timeEl) {
      const now = new Date();
      const hh = String(now.getHours()).padStart(2, '0');
      const mm = String(now.getMinutes()).padStart(2, '0');
      timeEl.textContent = `${hh}:${mm}`;
    }
  }

  function setupWidgets() {
    applyPulseSample(PULSE_SAMPLES[0]);

    const refreshBtn = document.getElementById('pulse-refresh');
    if (refreshBtn) {
      refreshBtn.addEventListener('click', () => {
        pulseIndex = (pulseIndex + 1) % PULSE_SAMPLES.length;
        applyPulseSample(PULSE_SAMPLES[pulseIndex]);
        showToast('已按需刷新系统状态');
      });
    }

    const captureForm = document.getElementById('capture-form');
    const captureInput = document.getElementById('capture-input');
    const captureList = document.getElementById('capture-list');
    const captureCount = document.getElementById('capture-count');

    if (captureForm && captureInput && captureList) {
      captureForm.addEventListener('submit', (e) => {
        e.preventDefault();
        const text = captureInput.value.trim();
        if (!text) return;

        const li = document.createElement('li');
        li.className = 'capture-item';

        const dot = document.createElement('span');
        dot.className = 'capture-dot dot-emerald';
        dot.setAttribute('aria-hidden', 'true');

        const spanText = document.createElement('span');
        spanText.className = 'capture-text';
        spanText.textContent = text;

        const tag = document.createElement('span');
        tag.className = 'capture-tag';
        tag.textContent = '刚刚';

        li.append(dot, spanText, tag);
        captureList.prepend(li);
        while (captureList.children.length > 3) {
          captureList.lastElementChild.remove();
        }
        if (captureCount) {
          captureCount.textContent = `${captureList.children.length} 项`;
        }
        captureInput.value = '';
        requestAnimationFrame(() => renderPanelGeometry(liveDeck));
        showToast('已写入随手暂存');
      });
    }

    document.querySelectorAll('[data-run-ext]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const ext = btn.dataset.runExt;
        if (ext === 'taskmgr') {
          showToast('任务管理器：EdgeDeck 仅占 17 MB · 0 后台红线异常');
        } else if (ext === 'radar') {
          showToast('HTML 工作台雷达：已扫描到 4 个本地工作台');
        } else if (ext === 'sysctrl') {
          showToast('系统快捷控制：防休眠 60m 就绪 · 零 TCC');
        } else {
          showToast('扩展执行成功 · 0 错误');
        }
      });
    });

    // Live Focus Hover-Peek on Vertical Live Deck Widgets
    const focusRows = Array.from(document.querySelectorAll('[data-focus-row]'));
    let hoverTimer = null;

    function expandFocusRow(targetRow) {
      focusRows.forEach((row) => {
        const pinned = row.dataset.pinned === 'true';
        const open = pinned || row === targetRow;
        row.classList.toggle('is-expanded', open);
        const head = row.querySelector('.focus-row-head');
        if (head) head.setAttribute('aria-expanded', open ? 'true' : 'false');
      });
      requestAnimationFrame(() => renderPanelGeometry(liveDeck));
    }

    focusRows.forEach((row) => {
      row.addEventListener('pointerenter', () => {
        if (state.side === 'top' || row.dataset.pinned === 'true') return;
        clearTimeout(hoverTimer);
        hoverTimer = setTimeout(() => expandFocusRow(row), 95);
      });

      const head = row.querySelector('.focus-row-head');
      if (head) {
        head.addEventListener('click', (e) => {
          if (e.target.closest('button')) return;
          if (state.side === 'top') return;
          const willOpen = !row.classList.contains('is-expanded');
          if (willOpen) {
            expandFocusRow(row);
          } else if (row.dataset.pinned !== 'true') {
            row.classList.remove('is-expanded');
            head.setAttribute('aria-expanded', 'false');
            requestAnimationFrame(() => renderPanelGeometry(liveDeck));
          }
        });
      }
    });

    document.querySelectorAll('[data-toggle-pin]').forEach((btn) => {
      btn.addEventListener('click', (e) => {
        e.stopPropagation();
        const row = btn.closest('[data-focus-row]');
        if (!row) return;
        const nextPinned = row.dataset.pinned !== 'true';
        row.dataset.pinned = nextPinned ? 'true' : 'false';
        row.classList.toggle('is-pinned', nextPinned);
        btn.textContent = nextPinned ? '固定' : '悬停';
        if (nextPinned) {
          row.classList.add('is-expanded');
        }
        requestAnimationFrame(() => renderPanelGeometry(liveDeck));
        showToast(nextPinned ? '已设为固定展开' : '已设为悬停聚焦模式');
      });
    });

    // Interactive Venom Liquid Edge Bulge on MacBook Bezel
    const venomStrip = document.getElementById('venom-bezel-strip');
    const venomFill = document.getElementById('venom-bezel-fill');
    const venomRim = document.getElementById('venom-bezel-rim');
    const venomDot = document.getElementById('venom-bezel-dot');

    function setVenomBulge(normY, amplitude) {
      if (!venomFill || !venomRim) return;
      const cy = Math.max(54, Math.min(206, normY * 260));
      const spread = 78;
      const y0 = Math.max(0, cy - spread);
      const y1 = Math.min(260, cy + spread);
      const peak = amplitude;
      const curve = `M 0 ${fmt(y0)} C 0 ${fmt(cy - spread * 0.48)} ${fmt(peak)} ${fmt(cy - spread * 0.30)} ${fmt(peak)} ${fmt(cy)} C ${fmt(peak)} ${fmt(cy + spread * 0.30)} 0 ${fmt(cy + spread * 0.48)} 0 ${fmt(y1)}`;
      venomFill.setAttribute('d', `${curve} Z`);
      venomRim.setAttribute('d', curve);
      if (venomDot) {
        venomDot.style.top = `${fmt((cy / 260) * 100)}%`;
      }
    }

    if (venomStrip) {
      setVenomBulge(0.5, 22);
      venomStrip.addEventListener('pointermove', (e) => {
        const rect = venomStrip.getBoundingClientRect();
        const normY = (e.clientY - rect.top) / Math.max(1, rect.height);
        setVenomBulge(normY, 34);
      });
      venomStrip.addEventListener('pointerleave', () => {
        setVenomBulge(0.5, 22);
      });
      venomStrip.addEventListener('click', () => {
        setLiveSide('left', { animate: true, ensureVisible: true });
      });
    }

    // Cards vs Hairline Comparison Focus Tabs
    const comparePair = document.getElementById('showcase-compare-pair');
    document.querySelectorAll('[data-compare-focus]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const focus = btn.dataset.compareFocus;
        if (comparePair) comparePair.dataset.focus = focus;
        document.querySelectorAll('[data-compare-focus]').forEach((b) => {
          b.classList.toggle('is-active', b === btn);
        });
      });
    });

    // Retina Screenshot Lightbox Gallery
    const lbDialog = document.getElementById('lightbox-dialog');
    const lbImg = document.getElementById('lightbox-img');
    const lbTitle = document.getElementById('lightbox-title');
    const lbDesc = document.getElementById('lightbox-desc');
    const lbCounter = document.getElementById('lightbox-counter');
    const lbTriggers = Array.from(document.querySelectorAll('[data-lightbox-src]'));
    let lbIndex = 0;

    function showLightboxAt(idx) {
      if (!lbDialog || lbTriggers.length === 0) return;
      lbIndex = (idx + lbTriggers.length) % lbTriggers.length;
      const item = lbTriggers[lbIndex];
      if (lbImg) {
        lbImg.src = item.dataset.lightboxSrc;
        lbImg.alt = item.dataset.lightboxTitle || 'EdgeDeck 实机截图';
      }
      if (lbTitle) lbTitle.textContent = item.dataset.lightboxTitle || '';
      if (lbDesc) lbDesc.textContent = item.dataset.lightboxDesc || '';
      if (lbCounter) lbCounter.textContent = `${lbIndex + 1} / ${lbTriggers.length}`;
      if (!lbDialog.open && typeof lbDialog.showModal === 'function') {
        lbDialog.showModal();
      }
    }

    lbTriggers.forEach((btn, idx) => {
      btn.addEventListener('click', () => showLightboxAt(idx));
    });

    const lbPrev = document.getElementById('lightbox-prev');
    const lbNext = document.getElementById('lightbox-next');
    const lbClose = document.getElementById('lightbox-close');
    if (lbPrev) lbPrev.addEventListener('click', () => showLightboxAt(lbIndex - 1));
    if (lbNext) lbNext.addEventListener('click', () => showLightboxAt(lbIndex + 1));
    if (lbClose && lbDialog) lbClose.addEventListener('click', () => lbDialog.close());
    if (lbDialog) {
      lbDialog.addEventListener('click', (e) => {
        if (e.target === lbDialog) lbDialog.close();
      });
      lbDialog.addEventListener('keydown', (e) => {
        if (e.key === 'ArrowLeft') { e.preventDefault(); showLightboxAt(lbIndex - 1); }
        if (e.key === 'ArrowRight') { e.preventDefault(); showLightboxAt(lbIndex + 1); }
      });
    }
  }

  /* ========================================================================
     5. Quick Search Palette (<dialog>, ⌃⌥Space) & Info Modal
     ======================================================================== */

  const QUICK_COMMANDS = [
    { id: 'starter-bundle', title: '打开 5 款零权限新手推荐套装', sub: '默认勾选 5 款纯本地零 TCC 组件，实时预览用法', kbd: '推荐', run: () => openStarterBundleDialog() },
    { id: 'plugins-manual', title: '浏览全部 18 款官方插件使用手册', sub: '左右交替曲面交互预览与场景指南', kbd: '手册', run: () => jumpToAllPluginsManual() },
    { id: 'skins-gallery', title: '浏览 52 款皮肤与 10 套三边联名套装', sub: '一键替换左、右、顶三边角色立绘与毒液配色', kbd: '皮肤', run: () => { const s = document.getElementById('skins-gallery'); if (s) s.scrollIntoView({ behavior: prefersReducedMotion() ? 'auto' : 'smooth' }); } },
    { id: 'surface-hairline', title: '切换极简三线框表面（Hairline）', sub: '1px 物理分隔线 + 2pt 左侧强调色锚条', kbd: '三线', run: () => { if (window.EdgeDeckLive) { window.EdgeDeckLive.setSurface('hairline'); window.EdgeDeckLive.openEdge('right'); } else { setSurface('hairline'); } } },
    { id: 'surface-cards', title: '切换卡片容器表面（Cards）', sub: '同心圆玻璃卡片分层布局', kbd: '卡片', run: () => { if (window.EdgeDeckLive) { window.EdgeDeckLive.setSurface('cards'); window.EdgeDeckLive.openEdge('right'); } else { setSurface('cards'); } } },
    { id: 'toggle-venom', title: '切换全周毒液液态磁吸模式', sub: '开启或关闭左/右/顶 120Hz 液态牵引高光', kbd: '毒液', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.toggleVenom(); } },
    { id: 'skin-cyber', title: '切换皮肤：Cyber Neon 赛博霓虹', sub: '高对比电光青晶 + 液态高光', kbd: '霓虹', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.applySingleSkin('cyber-neon'); else setSkin('cyber-neon'); } },
    { id: 'skin-porcelain', title: '切换皮肤：Porcelain 素瓷浅色', sub: '明亮通透，适配浅色桌面壁纸', kbd: '浅色', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.applySingleSkin('porcelain'); else setSkin('porcelain'); } },
    { id: 'skin-obsidian', title: '切换皮肤：Obsidian 曜石纯黑', sub: '与屏幕物理边框自然融为一体', kbd: '深色', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.applySingleSkin('obsidian'); else setSkin('obsidian'); } },
    { id: 'dock-top', title: '展开贴顶灵动岛（Dynamic Island）', sub: 'Compact 316×38px 紧凑展开至空投暂存带', kbd: '顶岛', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.setTopIslandState('expanded'); else setLiveSide('top', { animate: true, ensureVisible: true }); } },
    { id: 'dock-left', title: '弹出左侧 AI 智能体扩展坞', sub: 'AI 应用、多 Home 账号额度彩条与截图标签架', kbd: '左侧', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.openEdge('left'); else setLiveSide('left', { animate: true, ensureVisible: true }); } },
    { id: 'dock-right', title: '弹出右侧 Bento 小组件甲板', sub: '18 款官方组件、卡片/三线切换与随手记', kbd: '右侧', run: () => { if (window.EdgeDeckLive) window.EdgeDeckLive.openEdge('right'); else setLiveSide('right', { animate: true, ensureVisible: true }); } },
    { id: 'open-prompt', title: '复制 30 秒 AI 扩展提示词', sub: '粘贴给熟悉的 AI 助手即可生成组件', kbd: '共创', run: () => openInfoModal('prompt') },
  ];

  const qsInput = document.getElementById('qs-input');
  const qsResults = document.getElementById('qs-results');
  let qsFiltered = QUICK_COMMANDS.slice();
  let qsSelectedIndex = 0;

  function renderQuickSearchResults() {
    if (!qsResults) return;
    qsResults.textContent = '';
    if (qsFiltered.length === 0) {
      const empty = document.createElement('li');
      empty.className = 'qs-item';
      empty.textContent = '没有匹配的动作，试试输入「顶部」「浅色」或「扩展」';
      qsResults.appendChild(empty);
      return;
    }

    qsFiltered.forEach((cmd, idx) => {
      const li = document.createElement('li');
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = `qs-item${idx === qsSelectedIndex ? ' is-selected' : ''}`;
      btn.setAttribute('role', 'option');
      btn.setAttribute('aria-selected', idx === qsSelectedIndex ? 'true' : 'false');

      const left = document.createElement('span');
      const title = document.createElement('span');
      title.className = 'qs-item-title';
      title.textContent = cmd.title;
      const sub = document.createElement('span');
      sub.className = 'qs-item-sub';
      sub.textContent = cmd.sub;
      left.append(title, sub);

      const kbd = document.createElement('span');
      kbd.className = 'qs-item-kbd';
      kbd.textContent = cmd.kbd;

      btn.append(left, kbd);
      btn.addEventListener('click', () => {
        qsDialog.close();
        cmd.run();
      });
      li.appendChild(btn);
      qsResults.appendChild(li);
    });
  }

  function openQuickSearch() {
    if (!qsDialog) return;
    qsDialog.dataset.theme = state.theme;
    if (qsInput) qsInput.value = '';
    qsFiltered = QUICK_COMMANDS.slice();
    qsSelectedIndex = 0;
    renderQuickSearchResults();
    if (!qsDialog.open && typeof qsDialog.showModal === 'function') {
      qsDialog.showModal();
    }
    if (qsInput) qsInput.focus();
  }

  const infoDialog = document.getElementById('info-dialog');
  const infoTitle = document.getElementById('info-dialog-title');
  const infoBody = document.getElementById('info-dialog-body');
  const infoCopyBtn = document.getElementById('info-copy-btn');
  let activeCopyPayload = '';

  const MODAL_CONTENT = {
    download: {
      title: '获取 EdgeDeck（macOS 13+）',
      desc: 'EdgeDeck 采用原生 Swift 构建，支持 Apple Silicon 与 Intel 芯片。你可以在本地直接构建并启动应用包：',
      code: 'swift build -c release --product EdgeDeck\nopen ./dist/EdgeDeck.app',
      copyLabel: '复制构建命令',
    },
    repo: {
      title: 'EdgeDeck 开源结构与扩展范例',
      desc: '核心壳层、官方扩展与高阶展厅彼此解耦。你可以直接参考内置的 Hello Widget 与 Taskline 任务桥编写自己的本地扩展：',
      code: 'EdgeDeck/\n├── Sources/EdgeDeckCore/        # 三边停靠、抛掷物理、扩展信任库\n├── Sources/EdgeDeck/            # 建筑曲线玻璃界面与全局快搜\n├── extensions-examples/\n│   ├── hello-widget/            # 40 行免编译入门模板\n│   └── taskline-bridge/         # Taskline 官方任务桥\n└── examples/harvisbar-showcase/ # 高阶工作台案例包说明',
      copyLabel: '复制目录结构',
    },
    prompt: {
      title: '30 秒 AI 共创专属扩展提示词',
      desc: '复制下方提示词发给常用的 AI 助手，改写最后一句需求即可生成即装即用的本地扩展：',
      code: AI_EXTENSION_PROMPT,
      copyLabel: '复制扩展提示词',
    },
  };

  function openInfoModal(kind) {
    const data = MODAL_CONTENT[kind] || MODAL_CONTENT.download;
    if (!infoDialog || !infoTitle || !infoBody) return;
    infoTitle.textContent = data.title;
    infoBody.textContent = '';

    const p = document.createElement('p');
    p.style.margin = '0';
    p.textContent = data.desc;

    const pre = document.createElement('pre');
    pre.className = 'info-code';
    pre.textContent = data.code;

    infoBody.append(p, pre);
    activeCopyPayload = data.code;
    if (infoCopyBtn) infoCopyBtn.textContent = data.copyLabel;

    if (!infoDialog.open && typeof infoDialog.showModal === 'function') {
      infoDialog.showModal();
    }
  }

  function copyText(text, triggerBtn) {
    const finish = () => {
      if (triggerBtn) {
        const prev = triggerBtn.textContent;
        triggerBtn.textContent = '已复制到剪贴板';
        setTimeout(() => { triggerBtn.textContent = prev; }, 1800);
      }
      showToast('已复制到剪贴板');
    };

    if (navigator.clipboard && typeof navigator.clipboard.writeText === 'function') {
      navigator.clipboard.writeText(text).then(finish).catch(() => fallbackCopy(text, finish));
    } else {
      fallbackCopy(text, finish);
    }
  }

  function fallbackCopy(text, onDone) {
    const ta = document.createElement('textarea');
    ta.value = text;
    ta.setAttribute('readonly', '');
    ta.style.position = 'fixed';
    ta.style.opacity = '0';
    document.body.appendChild(ta);
    ta.select();
    try { document.execCommand('copy'); } catch (_) { /* ignore */ }
    ta.remove();
    if (onDone) onDone();
  }

  /* ========================================================================
     6. Event Wiring, Observers & Bootstrap
     ======================================================================== */

  function bindEvents() {
    document.querySelectorAll('[data-dock-btn]').forEach((btn) => {
      btn.addEventListener('click', () => {
        setLiveSide(btn.dataset.dockBtn, { animate: true });
      });
    });

    document.querySelectorAll('[data-surface-btn]').forEach((btn) => {
      btn.addEventListener('click', () => {
        setSurface(btn.dataset.surfaceBtn);
      });
    });

    document.querySelectorAll('[data-surface-toggle-btn]').forEach((btn) => {
      btn.addEventListener('click', toggleSurface);
    });

    document.querySelectorAll('[data-skin-btn]').forEach((btn) => {
      btn.addEventListener('click', () => {
        setSkin(btn.dataset.skinBtn);
      });
    });

    const themeBtn = document.getElementById('deck-theme-toggle');
    if (themeBtn) themeBtn.addEventListener('click', toggleTheme);
    const customizeBtn = document.getElementById('deck-customize-btn');
    if (customizeBtn) customizeBtn.addEventListener('click', toggleTheme);

    document.querySelectorAll('[data-theme-toggle-btn]').forEach((btn) => {
      btn.addEventListener('click', toggleTheme);
    });

    if (heroFlingBtn) {
      heroFlingBtn.addEventListener('click', () => {
        const next = state.side === 'top' ? 'right' : 'top';
        setLiveSide(next, { animate: true, ensureVisible: window.innerWidth >= 1240 });
      });
    }

    document.querySelectorAll('[data-art-edge]').forEach((btn) => {
      btn.addEventListener('click', () => {
        const target = btn.dataset.artEdge;
        if (!edgeArtWing) return;
        edgeArtWing.dataset.side = target;
        document.querySelectorAll('[data-art-edge]').forEach((b) => {
          const active = b.dataset.artEdge === target;
          b.classList.toggle('is-active', active);
          b.setAttribute('aria-pressed', active ? 'true' : 'false');
        });
        requestAnimationFrame(() => {
          renderPanelGeometry(edgeArtWing);
          animatePanelSpring(edgeArtWing, target);
        });
      });
    });

    const copyPromptBtn = document.getElementById('copy-prompt-btn');
    if (copyPromptBtn) {
      copyPromptBtn.addEventListener('click', () => copyText(AI_EXTENSION_PROMPT, copyPromptBtn));
    }

    const searchBtn = document.getElementById('deck-search-btn');
    if (searchBtn) searchBtn.addEventListener('click', openQuickSearch);

    const newExtBtn = document.getElementById('deck-new-ext-btn');
    if (newExtBtn) newExtBtn.addEventListener('click', () => openInfoModal('prompt'));

    const dlBtn = document.getElementById('open-download-btn');
    if (dlBtn) dlBtn.addEventListener('click', () => openInfoModal('download'));

    const repoBtn = document.getElementById('open-repo-btn');
    if (repoBtn) repoBtn.addEventListener('click', () => openInfoModal('repo'));

    document.querySelectorAll('[data-open-modal]').forEach((btn) => {
      btn.addEventListener('click', () => openInfoModal(btn.dataset.openModal));
    });

    document.querySelectorAll('[data-footer-dock]').forEach((btn) => {
      btn.addEventListener('click', () => {
        setLiveSide(btn.dataset.footerDock, { animate: true, ensureVisible: true });
        window.scrollTo({ top: 0, behavior: prefersReducedMotion() ? 'auto' : 'smooth' });
      });
    });

    if (peekTab) {
      peekTab.addEventListener('click', () => {
        state.userForceOpen = true;
        updatePeekAndVisibility();
        requestAnimationFrame(() => renderPanelGeometry(liveDeck));
      });
    }

    // Quick Search keyboard & filter
    if (qsInput) {
      qsInput.addEventListener('input', () => {
        const q = qsInput.value.trim().toLowerCase();
        qsFiltered = q
          ? QUICK_COMMANDS.filter((c) => `${c.title} ${c.sub} ${c.kbd}`.toLowerCase().includes(q))
          : QUICK_COMMANDS.slice();
        qsSelectedIndex = 0;
        renderQuickSearchResults();
      });
      qsInput.addEventListener('keydown', (e) => {
        if (e.key === 'ArrowDown') {
          e.preventDefault();
          qsSelectedIndex = (qsSelectedIndex + 1) % Math.max(1, qsFiltered.length);
          renderQuickSearchResults();
        } else if (e.key === 'ArrowUp') {
          e.preventDefault();
          qsSelectedIndex = (qsSelectedIndex - 1 + Math.max(1, qsFiltered.length)) % Math.max(1, qsFiltered.length);
          renderQuickSearchResults();
        } else if (e.key === 'Enter' && qsFiltered[qsSelectedIndex]) {
          e.preventDefault();
          const cmd = qsFiltered[qsSelectedIndex];
          qsDialog.close();
          cmd.run();
        }
      });
    }

    const qsClose = document.getElementById('qs-close');
    if (qsClose && qsDialog) qsClose.addEventListener('click', () => qsDialog.close());
    if (qsDialog) {
      qsDialog.addEventListener('click', (e) => {
        if (e.target === qsDialog) qsDialog.close();
      });
    }

    const infoClose = document.getElementById('info-dialog-close');
    const infoDone = document.getElementById('info-done-btn');
    if (infoClose && infoDialog) infoClose.addEventListener('click', () => infoDialog.close());
    if (infoDone && infoDialog) infoDone.addEventListener('click', () => infoDialog.close());
    if (infoCopyBtn) infoCopyBtn.addEventListener('click', () => copyText(activeCopyPayload, infoCopyBtn));
    if (infoDialog) {
      infoDialog.addEventListener('click', (e) => {
        if (e.target === infoDialog) infoDialog.close();
      });
    }

    // Global shortcut ⌃⌥Space (Ctrl+Alt+Space)
    window.addEventListener('keydown', (e) => {
      if (e.ctrlKey && e.altKey && e.code === 'Space') {
        e.preventDefault();
        openQuickSearch();
      }
    });

    // Tuck live panel cleanly when Full-Bleed Footer Stage is centered in view
    const footerStage = document.getElementById('footer-stage');
    if (footerStage && 'IntersectionObserver' in window) {
      const io = new IntersectionObserver(
        (entries) => {
          entries.forEach((entry) => {
            state.footerVisible = entry.isIntersecting && entry.intersectionRatio >= 0.32;
            if (!state.footerVisible) state.userForceOpen = false;
            updatePeekAndVisibility();
          });
        },
        { threshold: [0, 0.32, 0.6] }
      );
      io.observe(footerStage);
    }

    // ResizeObserver for crisp dynamic concave SVG curve re-rendering
    if ('ResizeObserver' in window) {
      const ro = new ResizeObserver((entries) => {
        entries.forEach((entry) => renderPanelGeometry(entry.target));
      });
      Object.keys(PANEL_CONFIG).forEach((id) => {
        const el = document.getElementById(id);
        if (el) ro.observe(el);
      });
    }

    window.addEventListener('resize', () => {
      updatePeekAndVisibility();
      refreshAllPanels();
    });
  }

  /* ========================================================================
     7. Swivora-Style 16-Plugin Interactive Manual & 5-Starter Bundle Sheet
     ======================================================================== */

  const STARTER_PLUGIN_IDS = [
    'system-controls',
    'clipboard-history',
    'mac-task-manager',
    'mac-spaces-windows',
    'mac-activity-heatmap',
  ];

  const OFFICIAL_PLUGINS = [
    {
      id: 'system-controls',
      name: '系统快捷控制',
      subtitle: '零权限防休眠、Finder 隐藏文件、网络代理探测与系统设置直达',
      category: 'system',
      badge: '官方推荐 · 零权限',
      isStarter: true,
      previewSide: 'right',
      gradient: ['#1D4ED8', '#3B82F6', '#06B6D4'],
      headline: '常用系统开关，贴边抬手即达。',
      story: '开会投屏或长任务运行前，无需层层翻找系统菜单，悬停右缘即可一键开启防休眠、切换隐藏文件显示或核对当前网络代理。',
      highlights: [
        ['一键防休眠守护', '调用系统原生 caffeinate 保持屏幕与任务常亮，可在微调面板自由设定默认防休眠时长。'],
        ['访达隐藏文件速切', '查看配置文件或清理工程目录时，单击即可切换隐藏文件可见性并即时生效。'],
        ['代理透视与设置直达', '直观显示当前系统代理状态与端口，一键跳转首选系统设置面板，全程零权限弹窗。'],
      ],
      states: [
        {
          chip: '防休眠 60m',
          pill: '点击切换：隐藏文件 & 代理',
          rows: [
            { label: '防休眠守护', val: '已开启 · 剩余 59m' },
            { label: '访达隐藏文件', val: '当前隐藏', tone: 'cobalt' },
            { label: '系统网络代理', val: '127.0.0.1:7890' },
          ],
        },
        {
          chip: '配置已生效',
          pill: '点击切回：防休眠常亮态',
          rows: [
            { label: '防休眠守护', val: '按需待命', tone: 'cobalt' },
            { label: '访达隐藏文件', val: '已显示 (.dotfiles)' },
            { label: '系统设置直达', val: '显示器与网络 ↗' },
          ],
        },
      ],
    },
    {
      id: 'clipboard-history',
      name: '剪贴板历史',
      subtitle: '零定时器事件驱动文本/链接/路径历史记录、置顶收藏与一键回填（自动跳过密码）',
      category: 'workspace',
      badge: '官方推荐 · 零权限',
      isStarter: true,
      previewSide: 'right',
      gradient: ['#4338CA', '#6366F1', '#A855F7'],
      headline: '复制过的文本、链接与路径，随时找回重贴。',
      story: '采用事件驱动机制在侧栏呼出与复制时轻量归档，后台零常驻轮询耗电，帮你稳妥留存刚刚滑过的代码片段、地址与常用回复。',
      highlights: [
        ['自动跳过密码与隐私项', '严格识别密码管理器与系统机密剪贴板标记，敏感口令绝不落盘，纯本地保存更安心。'],
        ['高频片段一键置顶', '支持将常用命令、网址或固定话术置顶锁定，不被后续新增的复制记录顶出列表。'],
        ['单击回填与条数可控', '点击任意条目即可写回系统剪贴板直接粘贴，支持单条清理与自定义历史保留上限。'],
      ],
      states: [
        {
          chip: '12 条记录',
          pill: '点击演示：一键回填剪贴板',
          rows: [
            { label: '★ swift test -Xswiftc', val: '已置顶' },
            { label: 'https://github.com/Harzva/EdgeDeck', val: '2 分钟前', tone: 'cobalt' },
            { label: '1Password 机密口令', val: '已自动跳过' },
          ],
        },
        {
          chip: '已写回剪贴板',
          pill: '点击切回：历史归档列表',
          rows: [
            { label: '✓ 已回填当前片段', val: '可直接 ⌘V' },
            { label: '★ swift test -Xswiftc', val: '置顶锁定' },
            { label: '本地保留上限', val: '40 条 · 零轮询', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'mac-task-manager',
      name: '任务管理器',
      subtitle: '应用内存聚合、异常高耗红线预警与后台程序内存透视（零 TCC）',
      category: 'system',
      badge: '官方推荐 · 零权限',
      isStarter: true,
      previewSide: 'right',
      gradient: ['#0F766E', '#10B981', '#3B82F6'],
      headline: '谁在悄悄吃内存，一眼揪出高耗应用。',
      story: '风扇提速或机身发烫时，无需打开厚重的活动监视器，滑出侧栏即可按应用合并查看真实内存占用与异常红线预警。',
      highlights: [
        ['按应用合并真实占用', '自动将主程序与关联渲染辅助进程聚合计算，告别零散进程列表带来的排查负担。'],
        ['两级红线预警可调', '内置桌面应用与后台程序两档内存阈值，可按本机内存容量自由微调报警红线。'],
        ['温和释放异常进程', '发现后台卡滞或异常膨胀的非关键进程时，点击操作按钮即可安全结束并回收内存。'],
      ],
      states: [
        {
          chip: '1 项超红线',
          chipWarn: true,
          pill: '点击演示：温和回收异常占用',
          rows: [
            { label: '浏览器渲染组 (14 进程)', val: '4.8 GB · 超红线', tone: 'warn' },
            { label: 'Xcode 构建服务', val: '1.9 GB', tone: 'cobalt' },
            { label: 'EdgeDeck 自身', val: '17 MB · 极轻' },
          ],
        },
        {
          chip: '全部健康',
          pill: '点击切回：红线预警视图',
          rows: [
            { label: '空闲可用内存', val: '+3.1 GB 已回收' },
            { label: '浏览器渲染组', val: '1.7 GB · 正常', tone: 'cobalt' },
            { label: 'EdgeDeck 自身', val: '17 MB · 0.0% CPU' },
          ],
        },
      ],
    },
    {
      id: 'mac-spaces-windows',
      name: '窗口与空间切换',
      subtitle: '零 TCC 列出多桌面空间与当前可见窗口，一键置前聚焦应用（不触发录屏）',
      category: 'system',
      badge: '官方推荐 · 零权限',
      isStarter: true,
      previewSide: 'right',
      gradient: ['#2563EB', '#4F46E5', '#7C3AED'],
      headline: '多屏与多桌面窗口，不开录屏也能一键聚焦。',
      story: '外接显示器或同时铺开十几个软件窗口时，无需授予屏幕录制权限，贴边一瞥即可看清运行中的前台应用并瞬间切回目标窗口。',
      highlights: [
        ['零录屏权限极速切窗', '完全不截取任何屏幕画面，清爽列出当前运行中的桌面应用，单击立即置前激活。'],
        ['一键呼出调度中心', '内置系统调度中心快捷按钮，手不离鼠即可纵览多桌面空间分布并顺滑切换。'],
        ['保存常用工作区场景', '支持将当前一组活跃应用保存为工作区场景，并可隐藏后台辅助小工具保持列表纯粹。'],
      ],
      states: [
        {
          chip: '2 台显示器',
          pill: '点击演示：一键聚焦工作区',
          rows: [
            { label: 'Cursor · EdgeDeck', val: '主屏 · 活跃' },
            { label: 'Claude Desktop', val: '副屏 · 点击置前', tone: 'cobalt' },
            { label: 'Safari 技术文档', val: '桌面 2', tone: 'cobalt' },
          ],
        },
        {
          chip: '场景已恢复',
          pill: '点击切回：多屏窗口清单',
          rows: [
            { label: '「AI 编码双屏」场景', val: '3 款应用已置前' },
            { label: '屏幕录制权限', val: '0 索取 · 纯原生' },
            { label: '系统调度中心', val: '贴边一键直达', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'mac-activity-heatmap',
      name: 'Mac 活跃热力图',
      subtitle: '每日用机时长热力图、连续打卡与 App 耗时分布（纯本地零权限）',
      category: 'system',
      badge: '官方推荐 · 零权限',
      isStarter: true,
      previewSide: 'right',
      gradient: ['#065F46', '#059669', '#34D399'],
      headline: '纯本地用机热力图，复盘每日专注节奏。',
      story: '无需开启屏幕录制或辅助功能授权，仅凭前台活跃应用切换事件在本地生成热力方块，你的专注足迹只留在自己的 Mac 上。',
      highlights: [
        ['点选查看单日明细', '悬停或点击任意日期方块，即可展开当日总活跃时长与主要应用的耗时比例条。'],
        ['连续专注天数打卡', '支持自定义每日高效时长门槛与展示周数，自动累计连续达标天数激励日常节奏。'],
        ['过滤干扰与随时清空', '可在配置中填写忽略应用名单排除挂机工具，并支持随时一键清空本地统计记录。'],
      ],
      states: [
        {
          chip: '连续 12 天',
          pill: '点击演示：展开单日应用耗时',
          rows: [
            { label: '今日专注总时长', val: '6h 42m' },
            { label: '近 12 周热力矩阵', val: '达标率 86%', tone: 'cobalt' },
            { label: '隐私存储策略', val: '100% 本机 JSON' },
          ],
        },
        {
          chip: '周四 · 6h 42m',
          pill: '点击切回：连续打卡总览',
          rows: [
            { label: 'Xcode / Swift', val: '3h 18m (49%)' },
            { label: 'Claude & Codex', val: '2h 04m (31%)', tone: 'cobalt' },
            { label: 'Safari 查阅资料', val: '1h 20m (20%)', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'botstudio-bridge',
      name: 'Bot Studio 连接器',
      subtitle: '只读发现本机 Bot Studio 桌面智能体，一键唤起对话或固定到左侧栏（零 TCC）',
      category: 'connector',
      badge: '效率连接器 · 零权限',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#4F46E5', '#7C3AED', '#EC4899'],
      headline: '把常用的桌面 Bot 钉在屏幕边缘随时唤起。',
      story: '只读发现本机已配置的 Bot Studio 桌面智能体角色，既可从侧边卡片一键拉起对话，也能把高频助手钉入左侧扩展坞。',
      highlights: [
        ['静默发现可用角色', '短超时只读查询本机桌面 Bot 清单；主程序未启动时温和展示一键开启入口，绝不卡顿。'],
        ['单击直达专属对话', '点击任意 Bot 行即可直接唤起对应角色会话窗口，省去多窗口翻找切换的步骤。'],
        ['固定至左侧扩展坞', '支持将高频 Bot 一键固定到左侧栏并附带来源标记，与常用开发软件同屏排布。'],
      ],
      states: [
        {
          chip: '4 个角色就绪',
          pill: '点击演示：固定至左侧扩展坞',
          rows: [
            { label: '架构评审助手', val: '在线 · 唤起对话' },
            { label: '发布巡检官', val: '钉入左侧栏 ↗', tone: 'cobalt' },
            { label: '文案润色伴侣', val: '待命', tone: 'cobalt' },
          ],
        },
        {
          chip: '已钉入左缘',
          pill: '点击切回：本机角色列表',
          rows: [
            { label: 'Bot · 架构评审助手', val: '已固定至左侧坞' },
            { label: '来源交接上下文', val: 'Handoff 已绑定', tone: 'cobalt' },
            { label: '防递归安全门禁', val: '只读 · 零误触' },
          ],
        },
      ],
    },
    {
      id: 'github-repo-radar',
      name: 'GitHub 仓库雷达',
      subtitle: '基于 gh CLI 透视本地/远端仓库状态、PR/Issue 与语言分布（零凭据自持）',
      category: 'workspace',
      badge: '代码工作流 · 零凭据自持',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#1E293B', '#334155', '#3B82F6'],
      headline: '云端与本地仓库同屏对照，告别分支漂移。',
      story: '直接复用本机已登录的 GitHub CLI 授权态，无需在扩展内粘贴任何个人密钥，即可一屏掌握多仓库同步状态与待审动态。',
      highlights: [
        ['线上线下同步比对', '自动对照远端仓库与本地代码目录，醒目标记未提交修改、仅在线上或未推送的分支。'],
        ['速览待办 PR 与 Issue', '按仓库快速读取最新拉取请求、问题单与版本发布状态，点击即可在浏览器直达。'],
        ['多账号与多目录适配', '支持自定义多个 GitHub 账号与本地工程扫描目录，轻松兼顾个人开源与团队仓库。'],
      ],
      states: [
        {
          chip: '8 仓已桥接',
          pill: '点击演示：查看待审 PR 动态',
          rows: [
            { label: 'Harzva/EdgeDeck', val: 'main · 已同步' },
            { label: 'Harzva/bot-studio', val: '2 项未推送', tone: 'warn' },
            { label: 'team/design-tokens', val: '仅线上 · 可克隆', tone: 'cobalt' },
          ],
        },
        {
          chip: '3 个待审 PR',
          pill: '点击切回：线上线下同步态',
          rows: [
            { label: 'PR #142 插件市场画廊', val: 'CI 全绿 · 待合并' },
            { label: 'Issue #139 拖拽传图', val: '已关联分支', tone: 'cobalt' },
            { label: '鉴权方式', val: '复用本机 gh CLI' },
          ],
        },
      ],
    },
    {
      id: 'project-discovery',
      name: '工程发现',
      subtitle: '只读聚合 Codex / Claude / Antigravity / OpenCode / Kimi 本地工程活动，一键打开目录并查看各工程所用智能体（零 TCC）',
      category: 'workspace',
      badge: '工程导航 · 原生加速',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#0EA5E9', '#2563EB', '#6366F1'],
      headline: '自动汇总活跃工程，看清每个项目用过哪些智能体。',
      story: '只读聚合主流编程助手的最近工程足迹与本地代码仓，以工程路径为主键清晰归并，跨周接续开发或多工具协作不再迷路。',
      highlights: [
        ['多智能体协作徽章', '直观标注每个工程参与过的 Codex、Claude、Antigravity、OpenCode 或 Kimi 记录。'],
        ['分支状态与面板识别', '自动探测当前 Git 分支、未提交变更以及工程内 HTML 工作台，支持一键预览。'],
        ['访达与终端一步直达', '点击操作按钮即可在访达打开工程、在终端进入目录或将其固定到左侧常用栏。'],
      ],
      states: [
        {
          chip: '9 个活跃工程',
          pill: '点击演示：展开工程协作足迹',
          rows: [
            { label: 'EdgeDeck', val: 'Claude · Codex · AGY' },
            { label: 'WatchPaw', val: 'Git · main + 工作台', tone: 'cobalt' },
            { label: 'rust-core', val: 'Codex · 干净工作区' },
          ],
        },
        {
          chip: '毫秒级扫描',
          pill: '点击切回：多工程智能体总览',
          rows: [
            { label: '关联工作台', val: 'website/index.html ↗' },
            { label: '快捷打开方式', val: '访达 / 终端 / 钉入左栏', tone: 'cobalt' },
            { label: '隐私目录隔离', val: '零 TCC 桌面免打扰' },
          ],
        },
      ],
    },
    {
      id: 'html-workbench-radar',
      name: 'HTML 工作台雷达',
      subtitle: '按自定义关键字索引 index.html / main.html 与本地工作台，一键打开或钉入左侧',
      category: 'workspace',
      badge: '工作台索引 · 原生加速',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#0284C7', '#0D9488', '#10B981'],
      headline: '散落在各工程里的 HTML 面板，秒级搜出钉入侧栏。',
      story: '专为习惯用单页 HTML 制作实验看板、评估报告与本地小工具的创作者设计，按自定义关键字快速索引并变成侧边常驻工作台。',
      highlights: [
        ['文件名与标题双匹配', '同时支持按 index.html、main.html 等文件名与网页标题关键字精准定位目标面板。'],
        ['零拷贝钉入左侧甲板', '无需移动或复制原文件，一键钉入即可在 EdgeDeck 左侧内嵌展开或独立窗口打开。'],
        ['扫描目录与层级可控', '可在微调面板自由配置扫描根目录、最大递归深度与展示上限，自动跳过缓存目录。'],
      ],
      states: [
        {
          chip: '6 个本地面板',
          pill: '点击演示：零拷贝钉入左侧栏',
          rows: [
            { label: '评测对比看板.html', val: '一键钉入左侧' },
            { label: '算力实验报告/index.html', val: '内嵌预览 ↗', tone: 'cobalt' },
            { label: '海报排版工坊/main.html', val: '已匹配标题', tone: 'cobalt' },
          ],
        },
        {
          chip: '已挂载工作台',
          pill: '点击切回：面板雷达列表',
          rows: [
            { label: '评测对比看板.html', val: '已在左侧就绪' },
            { label: '文件存储方式', val: '受管软链 · 零复制' },
            { label: '缓存目录过滤', val: '自动跳过 node_modules', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'colab-gpu-monitor',
      name: 'Colab GPU 监控',
      subtitle: 'Google Colab 算力会话 · 零残留守护与一键关机',
      category: 'ai',
      badge: 'AI 与算力 · 防遗忘空跑',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#D97706', '#EA580C', '#DC2626'],
      headline: '云端 Colab 算力会话实时守望，下班一键清零。',
      story: '跑完模型微调或评测实验后怕忘记断开运行时？滑出侧边栏即可确认当前活跃 Colab GPU 会话与连接时长，守住宝贵算力配额。',
      highlights: [
        ['活跃 GPU 会话速览', '集中展示当前在线的云端显卡会话、实例状态与持续运行摘要，有无残留一目了然。'],
        ['按需同步零后台耗电', '仅在展开侧栏或点击刷新时拉取最新快照，平时收起保持零后台网络请求。'],
        ['一键停止全部会话', '合盖离开前点击一次即可批量终止所有残留运行时，彻底告别算力空跑焦虑。'],
      ],
      states: [
        {
          chip: '1 台 A100 运行中',
          chipWarn: true,
          pill: '点击演示：下班一键停止残留',
          rows: [
            { label: 'finetune-eval.ipynb', val: 'A100 · 已跑 2h 15m', tone: 'warn' },
            { label: '显存峰值占用', val: '31.4 / 40 GB', tone: 'cobalt' },
            { label: '后台网络轮询', val: '0 · 按需同步' },
          ],
        },
        {
          chip: '0 残留空跑',
          pill: '点击切回：活跃算力监控态',
          rows: [
            { label: '全部云端运行时', val: '已安全断开清零' },
            { label: '算力配额守护', val: '零夜间空跑消耗' },
            { label: '下次同步时机', val: '展开侧栏时触发', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'gpu-servers',
      name: 'GPU 与算力服务器',
      subtitle: '并行 SSH 探测 GPU 显存 / 温度 / 负载与一键终端',
      category: 'ai',
      badge: 'AI 与算力 · 集群巡检',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#6D28D9', '#4F46E5', '#0EA5E9'],
      headline: '多台远程 GPU 服务器显存、温度与负载同屏巡检。',
      story: '无需逐台切终端敲命令，直接复用本机已有 SSH 配置并行探测多台训练机显卡占用，哪台卡空闲可以立刻投递任务一看便知。',
      highlights: [
        ['并行汇总显存与温度', '同时采集多节点的 GPU 利用率、显存余量与核心温度，高负载机器醒目分色提示。'],
        ['沿用系统 SSH 免密配置', '直接复用 ~/.ssh 标准主机别名发起只读查询，不在扩展内重复保存服务器密码。'],
        ['单击直连 SSH 终端', '选定空闲算力节点后，点击卡片动作即可一键在本地终端打开对应 SSH 会话。'],
      ],
      states: [
        {
          chip: '3 节点在线',
          pill: '点击演示：筛选空闲卡直连终端',
          rows: [
            { label: 'gpu-node-01 (4×4090)', val: '空闲 3 张 · 42°C' },
            { label: 'train-a800-02', val: '满载 96% · 71°C', tone: 'warn' },
            { label: 'eval-l40s-03', val: '全部空闲 · 38°C' },
          ],
        },
        {
          chip: 'SSH 已就绪',
          pill: '点击切回：多节点显存总览',
          rows: [
            { label: '直连 gpu-node-01', val: '终端会话已拉起 ↗' },
            { label: '可用显存余量', val: '72 / 96 GB 空闲' },
            { label: '凭据安全策略', val: '复用 ~/.ssh 免密', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'taskline-bridge',
      name: 'Taskline 任务桥',
      subtitle: '安全桥接 Taskline 晾衣绳任务与 Agent 注册表',
      category: 'connector',
      badge: '生态联动 · 任务协同',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#0D9488', '#0284C7', '#4F46E5'],
      headline: '在屏幕边缘速览待办晾衣绳，随手挂入新任务。',
      story: '与桌面任务编排工具 Taskline 无缝配合，写代码或读文档途中想到的新待办无需切走当前窗口，在侧栏即可随手挂入并追踪进度。',
      highlights: [
        ['实时同步任务与执行态', '清晰汇总本机任务队列中的待处理、执行中与已完成计数，同步展示已注册智能体状态。'],
        ['安全脱敏快速记待办', '支持直接从侧栏挂入新任务卡片，写入时自动执行原子落盘与敏感令牌脱敏保护。'],
        ['一键唤起主编排台', '需要进一步拆解多步执行计划时，单击即可打开 Taskline 主界面无缝接力。'],
      ],
      states: [
        {
          chip: '2 项执行中',
          pill: '点击演示：从侧栏随手挂入新待办',
          rows: [
            { label: '插件市场视觉走查', val: '执行中 · Agent' },
            { label: '发布 v0.9.1 更新日志', val: '待处理', tone: 'cobalt' },
            { label: '离线归档校验', val: '已完成 ✓' },
          ],
        },
        {
          chip: '原子写入成功',
          pill: '点击切回：晾衣绳任务队列',
          rows: [
            { label: '+ 补充移动端响应式验证', val: '已挂入队列' },
            { label: '敏感字段脱敏保护', val: '已启用 · 安全落盘' },
            { label: 'Taskline 主编排台', val: '单击无缝接力 ↗', tone: 'cobalt' },
          ],
        },
      ],
    },
    {
      id: 'agent-sessions-radar',
      name: '智能体活跃会话雷达',
      subtitle: '零 TCC 探测 Antigravity / Bot Studio / Codex / Claude Code / Kimi 活跃会话并推送左侧角标',
      category: 'connector',
      badge: '智能体协同 · 零权限',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#7C3AED', '#C026D3', '#F43F5E'],
      headline: '各路 AI 助手谁在忙、额度剩多少，一屏尽收眼底。',
      story: '多线并行使用 Claude Code、Codex、Antigravity 与 Kimi 时，自动汇总活跃会话并向左侧应用图标推送实时数字角标与环形额度盘。',
      highlights: [
        ['左侧应用实时数字角标', '探测时间窗内的活跃本地会话数，自动点亮左侧栏对应 AI 软件图标右上角的活跃角标。'],
        ['环形额度盘悬停看重置', '并排展示多助手彩色进度环，点击可切换已用或剩余口径，悬停查看 5 小时与周限额重置时间。'],
        ['监控名单与时间窗可调', '可在参数面板自由勾选需要追踪的智能体、调整活跃判定分钟数或隐藏空闲助手。'],
      ],
      states: [
        {
          chip: '5 个活跃会话',
          pill: '点击演示：切换剩余额度与重置时间',
          rows: [
            { label: 'Claude Code · 2 会话', val: '已用 32% · 角标已亮' },
            { label: 'Codex · 2 会话', val: '已用 18%', tone: 'cobalt' },
            { label: 'Antigravity · 1 会话', val: '活跃中' },
          ],
        },
        {
          chip: '剩余额度口径',
          pill: '点击切回：活跃会话角标视图',
          rows: [
            { label: 'Claude 5h 窗口剩余', val: '剩余 68% · 18:00 重置' },
            { label: 'Codex 周限额剩余', val: '剩余 86%', tone: 'cobalt' },
            { label: '左侧扩展坞角标', val: '已实时同步 (5)' },
          ],
        },
      ],
    },
    {
      id: 'proxy-rules-radar',
      name: '代理规则与连接雷达',
      subtitle: '零 TCC 透视 ProxyBridge / Clash / Mihomo 代理规则、内核状态与实时连接',
      category: 'connector',
      badge: '网络诊断 · 零权限',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#1E3A8A', '#0284C7', '#06B6D4'],
      headline: '分流规则、代理内核与活跃连接数透明可查。',
      story: '接口偶发超时或拉取依赖缓慢时，滑开侧栏即可确认 ProxyBridge、Mihomo 或 Clash 内核在线状态、控制端口与当前分流命中。',
      highlights: [
        ['主流代理内核自动识别', '零权限只读检测本机 ProxyBridge 规则与 Clash / Mihomo 控制接口，无需繁琐抓包排查。'],
        ['实时连接与规则概览', '直观呈现当前活跃连接数与核心分流规则条数，支持自定义控制端口号与最大展示数量。'],
        ['一键呼出代理客户端', '需要切换出站节点或调整分流模式时，点击卡片按钮即可直接打开本机代理管理应用。'],
      ],
      states: [
        {
          chip: 'Mihomo 在线',
          pill: '点击演示：透视分流命中明细',
          rows: [
            { label: '代理内核与控制端口', val: 'Rule 模式 · :9090' },
            { label: '当前活跃并发连接', val: '28 条连接', tone: 'cobalt' },
            { label: '已加载分流规则', val: '1,420 条生效中' },
          ],
        },
        {
          chip: '分流命中正常',
          pill: '点击切回：内核与连接总览',
          rows: [
            { label: 'api.anthropic.com', val: 'AI 专线节点 · 38ms' },
            { label: 'github.com', val: '高速直连/代理', tone: 'cobalt' },
            { label: '本机局域网流量', val: 'DIRECT 直连' },
          ],
        },
      ],
    },
    {
      id: 'context-press',
      name: 'ContextPress 选题工坊',
      subtitle: '从本地 AI 工程会话提炼脱敏 StoryPack、公众号与小红书草稿',
      category: 'workspace',
      badge: '内容创作 · 自动脱敏',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#BE185D', '#E11D48', '#F59E0B'],
      headline: '把每日真实的 AI 实战会话，提炼成可发布的创作素材包。',
      story: '写技术复盘、公众号长文或小红书图文不再面对空白页，从近期高价值本地会话中自动梳理问题、转折与成果，并默认剔除隐私路径。',
      highlights: [
        ['按价值分筛选实战素材', '支持设定统计天数、最低素材评分阈值与仅看含图视频会话，快速锁定有故事感的记录。'],
        ['一键生成脱敏 StoryPack', '自动清洗本机目录路径与敏感凭据字段，提炼出结构清晰的背景痛点与解决脉络。'],
        ['公众号与小红书双草稿', '内置长文叙事与小红书短图文两套结构模板，一键输出初稿供你润色定稿。'],
      ],
      states: [
        {
          chip: '3 篇高分素材',
          pill: '点击演示：生成脱敏双平台初稿',
          rows: [
            { label: '物理内存瘦身实战复盘', val: '评分 94 · 含对比图' },
            { label: '跨应用拖拽直传设计', val: '评分 89', tone: 'cobalt' },
            { label: '隐私路径与凭据清洗', val: '默认开启 ✓' },
          ],
        },
        {
          chip: 'StoryPack 已就绪',
          pill: '点击切回：高价值会话选题库',
          rows: [
            { label: '公众号深度复盘草稿', val: '已生成 · 2,400 字' },
            { label: '小红书 6 图卡片提纲', val: '已生成 · 去广感', tone: 'cobalt' },
            { label: '本机路径与密钥检查', val: '0 敏感残留' },
          ],
        },
      ],
    },
    {
      id: 'hello-widget',
      name: 'Hello Widget',
      subtitle: '40 行免编译 EdgeDeck 扩展起点，可随时让 AI 续写',
      category: 'workspace',
      badge: '30 秒上手 · 入门模板',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#6366F1', '#8B5CF6', '#EC4899'],
      headline: '仅需 40 行脚本，开启你的第一个免编译边缘组件。',
      story: '最纯粹的 EdgeDeck 扩展最小范本：无需安装编译工具链，改一行脚本文字或把想法说给 AI 助手，保存瞬间即可在屏幕边缘热加载生效。',
      highlights: [
        ['一眼看懂清单与脚本结构', '用最精简的 manifest.json 与标准输出脚本，清晰示范状态徽章、指标格与列表行写法。'],
        ['完整体验动作按钮闭环', '内置交互演示动作，点击即可感受侧栏按钮调用脚本并实时刷新卡片反馈的全流程。'],
        ['一键交给 Agent 续写改造', '点击「让 Agent 微调」描述你的需求，半分钟就能把它演进为盯端口、看构建或查汇率卡片。'],
      ],
      states: [
        {
          chip: '40 行零依赖',
          pill: '点击演示：一句话让 Agent 改造',
          rows: [
            { label: 'manifest.json + run.py', val: '保存即热重载' },
            { label: '示例交互动作 ping', val: '响应耗时 9ms', tone: 'cobalt' },
            { label: 'SHA-256 目录树指纹', val: '已核验放行' },
          ],
        },
        {
          chip: '已演进为新组件',
          pill: '点击切回：40 行最小入门模板',
          rows: [
            { label: '本地端口守望 (:3000 / :8080)', val: '2 项在线 · 一键重启' },
            { label: '任务包提示词开销', val: '约 276 tokens', tone: 'cobalt' },
            { label: '构建编译等待', val: '0 秒 · 免编译' },
          ],
        },
      ],
    },
    {
      id: 'multi-home-accounts',
      name: '多 Home 账号与启动器',
      subtitle: '按智能体聚合默认与隔离 Home 账号，一键拉起 CLI 与桌面 App（零 TCC）',
      category: 'workspace',
      badge: '多账号 · 零 TCC',
      isStarter: false,
      previewSide: 'left',
      gradient: ['#0EA5E9', '#6366F1', '#8B5CF6'],
      headline: '多个隔离 AI Home 账号，颜色额度一目了然。',
      story: '自动聚合本机 Google、Codex、Claude、Kimi 等多套隔离 HOME 目录与真实运行态，在左侧扩展坞展示健康度色条，支持一键拉起 CLI 终端或对应桌面客户端。',
      highlights: [
        ['多账号颜色健康度条', '实时追踪各账号剩余额度与注意力状态，单账号智能体自动扁平为单行直拉入口。'],
        ['CLI / APP 运行态探测', '严格白名单参数校验，自动跳过不存在路径与 TCC 受保护目录，0 弹窗零干扰。'],
        ['直达访达 Home 目录', '遇到凭证核对或日志排障时，单击即可在访达中定位目标账号对应的隔离目录。'],
      ],
      states: [
        {
          chip: '5 组隔离 Home',
          pill: '点击演示：一键拉起 Codex CLI',
          rows: [
            { label: 'Google Ultra · 主账号', val: '84% · 绿灯充裕' },
            { label: 'Codex Multi-Home (3)', val: '62% · CLI + APP 就绪', tone: 'cobalt' },
            { label: 'Claude Work · 隔离目录', val: '31% · 建议切换' },
          ],
        },
        {
          chip: '已拉起终端会话',
          pill: '点击切回：多账号额度概览',
          rows: [
            { label: 'HOME 隔离注入', val: '已安全生效' },
            { label: '运行态探针', val: 'CLI 进程活跃 · 0 冲突', tone: 'cobalt' },
            { label: 'TCC 隐私弹窗', val: '0 次触发' },
          ],
        },
      ],
    },
    {
      id: 'devspace-roots',
      name: 'DevSpace 授权目录',
      subtitle: '粘贴本地项目路径到 DevSpace 允许目录，一键重载服务',
      category: 'workspace',
      badge: '本地工作区 · 一键重载',
      isStarter: false,
      previewSide: 'right',
      gradient: ['#10B981', '#06B6D4', '#3B82F6'],
      headline: '粘贴项目路径，瞬间打通本地 DevSpace 授权边界。',
      story: '配合剪贴板路径直粘贴功能，把新工程根目录一键写入 DevSpace 授权白名单并自动重载本机服务，无需手动翻找配置文件。',
      highlights: [
        ['路径即点即加', '从剪贴板或工作台直接提取绝对路径，去重校验后原子写入授权目录列表。'],
        ['安全重载本机服务', '内置 20 秒超时保护的原子重载动作，改动立即生效且保留清晰回执。'],
        ['随时审计当前授权', '侧栏卡片只读展示已授权根目录数量与最新条目，不泄露环境变量或密钥。'],
      ],
      states: [
        {
          chip: '6 个已授权目录',
          pill: '点击演示：追加新工程路径并重载',
          rows: [
            { label: '/Volumes/SanDisk/Builds/EdgeDeck', val: '已授权 · 活跃' },
            { label: '/Users/mac/Projects/BotStudio', val: '已授权 · 只读核验', tone: 'cobalt' },
            { label: 'DevSpace 本地服务', val: '在线 · 端口正常' },
          ],
        },
        {
          chip: '重载成功 ✓',
          pill: '点击切回：授权目录清单',
          rows: [
            { label: '+ 新增工程根目录', val: '已写入白名单' },
            { label: '服务重载耗时', val: '1.2s · 零报错', tone: 'cobalt' },
            { label: '配置文件安全校验', val: 'SHA-256 完整' },
          ],
        },
      ],
    },
  ];

  const CATEGORY_LABELS = {
    system: '系统与监控',
    workspace: '工作台',
    ai: 'AI 与算力',
    connector: '效率连接器',
  };

  const pluginManualState = {
    filter: 'starter',
    demoStepById: {},
    selectedBundleIds: new Set(STARTER_PLUGIN_IDS),
    focusedStarterId: STARTER_PLUGIN_IDS[0],
  };

  function createPluginStageCard(plugin) {
    const stepIdx = pluginManualState.demoStepById[plugin.id] ? 1 : 0;
    const demo = plugin.states[stepIdx] || plugin.states[0];
    const side = plugin.previewSide === 'left' ? 'left' : 'right';

    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'plugin-stage-card';
    btn.dataset.previewSide = side;
    btn.dataset.pluginStageId = plugin.id;
    btn.style.background = `linear-gradient(145deg, ${plugin.gradient[0]} 0%, ${plugin.gradient[1]} 52%, ${plugin.gradient[2]} 100%)`;
    btn.setAttribute('aria-label', `${plugin.name} 交互预览舞台，${demo.pill}`);

    const ambient = document.createElement('div');
    ambient.className = 'plugin-stage-ambient';
    ambient.setAttribute('aria-hidden', 'true');
    const ambTop = document.createElement('div');
    ambTop.className = 'plugin-stage-ambient-top';
    for (let i = 0; i < 3; i += 1) {
      ambTop.appendChild(document.createElement('i'));
    }
    const ambTag = document.createElement('span');
    ambTag.textContent = side === 'left' ? '左缘贴边' : '右缘贴边';
    ambTop.appendChild(ambTag);
    const ambBar1 = document.createElement('div');
    ambBar1.className = 'plugin-stage-ambient-bar';
    const ambBar2 = document.createElement('div');
    ambBar2.className = 'plugin-stage-ambient-bar short';
    ambient.append(ambTop, ambBar1, ambBar2);

    const wing = document.createElement('div');
    wing.className = 'plugin-stage-wing';
    const svgNS = 'http://www.w3.org/2000/svg';
    const svg = document.createElementNS(svgNS, 'svg');
    svg.setAttribute('class', 'plugin-stage-wing-svg');
    svg.setAttribute('viewBox', '0 0 232 216');
    svg.setAttribute('preserveAspectRatio', 'none');
    svg.setAttribute('aria-hidden', 'true');
    const { rimPath, fillPath } = buildArchitecturalPaths(side, 232, 216, 18, 20);
    const pathFill = document.createElementNS(svgNS, 'path');
    pathFill.setAttribute('d', fillPath);
    pathFill.setAttribute('fill', 'rgba(8, 9, 15, 0.94)');
    const pathRim = document.createElementNS(svgNS, 'path');
    pathRim.setAttribute('d', rimPath);
    pathRim.setAttribute('fill', 'none');
    pathRim.setAttribute('stroke', 'rgba(255, 255, 255, 0.22)');
    pathRim.setAttribute('stroke-width', '1.2');
    svg.append(pathFill, pathRim);

    const wingBody = document.createElement('div');
    wingBody.className = 'plugin-stage-wing-body';
    const head = document.createElement('div');
    head.className = 'plugin-stage-wing-head';
    const nameEl = document.createElement('span');
    nameEl.className = 'plugin-stage-wing-name';
    nameEl.textContent = plugin.name;
    const chipEl = document.createElement('span');
    chipEl.className = `plugin-stage-wing-chip${demo.chipWarn ? ' is-warn' : ''}`;
    chipEl.textContent = demo.chip;
    head.append(nameEl, chipEl);

    const rowsWrap = document.createElement('div');
    rowsWrap.className = 'plugin-stage-demo-rows';
    demo.rows.forEach((r) => {
      const rowEl = document.createElement('div');
      rowEl.className = 'plugin-stage-demo-row';
      const lbl = document.createElement('span');
      lbl.className = 'plugin-stage-demo-label';
      lbl.textContent = r.label;
      const val = document.createElement('span');
      val.className = `plugin-stage-demo-val${r.tone === 'warn' ? ' is-warn' : r.tone === 'cobalt' ? ' is-cobalt' : ''}`;
      val.textContent = r.val;
      rowEl.append(lbl, val);
      rowsWrap.appendChild(rowEl);
    });

    wingBody.append(head, rowsWrap);
    wing.append(svg, wingBody);

    const pill = document.createElement('span');
    pill.className = 'plugin-stage-pill';
    pill.textContent = demo.pill;

    btn.append(ambient, wing, pill);
    btn.addEventListener('click', () => {
      pluginManualState.demoStepById[plugin.id] = stepIdx === 0 ? 1 : 0;
      renderPluginManualStream();
      const starterDialog = document.getElementById('starter-bundle-dialog');
      if (starterDialog && starterDialog.open && pluginManualState.focusedStarterId === plugin.id) {
        renderStarterPreview();
      }
    });

    return btn;
  }

  function createHighlightsList(highlights) {
    const ul = document.createElement('ul');
    ul.className = 'plugin-manual-points';
    highlights.forEach(([title, detail]) => {
      const li = document.createElement('li');
      const strong = document.createElement('strong');
      strong.textContent = `${title}：`;
      li.append(strong, document.createTextNode(detail));
      ul.appendChild(li);
    });
    return ul;
  }

  function toggleBundleSelection(pluginId) {
    if (pluginManualState.selectedBundleIds.has(pluginId)) {
      pluginManualState.selectedBundleIds.delete(pluginId);
    } else {
      pluginManualState.selectedBundleIds.add(pluginId);
    }
    renderPluginManualStream();
    renderStarterDialog();
  }

  function getFilteredPlugins() {
    const f = pluginManualState.filter;
    if (f === 'starter') {
      return STARTER_PLUGIN_IDS
        .map((id) => OFFICIAL_PLUGINS.find((p) => p.id === id))
        .filter(Boolean);
    }
    if (f === 'all') return OFFICIAL_PLUGINS;
    return OFFICIAL_PLUGINS.filter((p) => p.category === f);
  }

  function renderPluginManualStream() {
    const stream = document.getElementById('plugin-manual-stream');
    if (!stream) return;
    stream.textContent = '';

    const list = getFilteredPlugins();
    list.forEach((plugin, idx) => {
      const row = document.createElement('article');
      row.className = `plugin-manual-row${idx % 2 === 1 ? ' is-reversed' : ''}`;
      row.dataset.pluginId = plugin.id;

      const stageCard = createPluginStageCard(plugin);

      const copy = document.createElement('div');
      copy.className = 'plugin-manual-copy';

      const badges = document.createElement('div');
      badges.className = 'plugin-manual-badges';
      if (plugin.isStarter) {
        const st = document.createElement('span');
        st.className = 'plugin-badge-starter';
        st.textContent = plugin.badge;
        badges.appendChild(st);
      } else {
        const cat = document.createElement('span');
        cat.className = 'plugin-badge-cat';
        cat.textContent = plugin.badge;
        badges.appendChild(cat);
      }
      const catTag = document.createElement('span');
      catTag.className = 'plugin-badge-cat';
      catTag.textContent = CATEGORY_LABELS[plugin.category] || '官方扩展';
      badges.appendChild(catTag);

      const meta = document.createElement('span');
      meta.className = 'plugin-badge-meta';
      meta.textContent = plugin.id;
      badges.appendChild(meta);

      const h3 = document.createElement('h3');
      h3.className = 'plugin-manual-headline';
      h3.textContent = plugin.headline;

      const story = document.createElement('p');
      story.className = 'plugin-manual-story';
      story.textContent = plugin.story;

      const points = createHighlightsList(plugin.highlights);

      const actions = document.createElement('div');
      actions.className = 'plugin-manual-actions';
      const toggleBtn = document.createElement('button');
      toggleBtn.type = 'button';
      const selected = pluginManualState.selectedBundleIds.has(plugin.id);
      toggleBtn.className = `plugin-bundle-toggle-pill${selected ? ' is-selected' : ''}`;
      toggleBtn.setAttribute('aria-pressed', selected ? 'true' : 'false');
      toggleBtn.textContent = selected ? '✓ 已加入安装清单' : '+ 加入安装清单';
      toggleBtn.addEventListener('click', () => toggleBundleSelection(plugin.id));
      actions.appendChild(toggleBtn);

      copy.append(badges, h3, story, points, actions);
      row.append(stageCard, copy);
      stream.appendChild(row);
    });

    const expandFooter = document.querySelector('.plugins-expand-footer');
    const expandBtn = document.getElementById('plugin-manual-expand-btn');
    if (expandFooter && expandBtn) {
      if (pluginManualState.filter === 'all') {
        expandFooter.hidden = true;
      } else {
        expandFooter.hidden = false;
        expandBtn.textContent = `展开全部 ${OFFICIAL_PLUGINS.length} 款官方插件手册`;
      }
    }
  }

  function setPluginFilter(nextFilter) {
    pluginManualState.filter = nextFilter;
    document.querySelectorAll('[data-plugin-filter]').forEach((btn) => {
      const active = btn.dataset.pluginFilter === nextFilter;
      btn.classList.toggle('is-active', active);
      btn.setAttribute('aria-selected', active ? 'true' : 'false');
    });
    renderPluginManualStream();
  }

  function renderStarterPreview() {
    const previewCol = document.getElementById('starter-preview-col');
    if (!previewCol) return;
    previewCol.textContent = '';
    const plugin =
      OFFICIAL_PLUGINS.find((p) => p.id === pluginManualState.focusedStarterId) || OFFICIAL_PLUGINS[0];
    if (!plugin) return;

    const stageCard = createPluginStageCard(plugin);

    const headline = document.createElement('h4');
    headline.className = 'plugin-manual-headline';
    headline.style.fontSize = '18px';
    headline.textContent = `${plugin.name} — ${plugin.headline}`;

    const story = document.createElement('p');
    story.className = 'plugin-manual-story';
    story.textContent = plugin.story;

    const box = document.createElement('div');
    box.className = 'starter-preview-box';
    box.appendChild(createHighlightsList(plugin.highlights));

    previewCol.append(stageCard, headline, story, box);
  }

  function renderStarterDialog() {
    const listWrap = document.getElementById('starter-checklist-items');
    const toggleAllBtn = document.getElementById('starter-toggle-all-btn');
    const copyGuideBtn = document.getElementById('starter-copy-guide-btn');
    if (!listWrap) return;

    listWrap.textContent = '';
    const starterPlugins = STARTER_PLUGIN_IDS
      .map((id) => OFFICIAL_PLUGINS.find((p) => p.id === id))
      .filter(Boolean);

    let checkedStarterCount = 0;
    starterPlugins.forEach((plugin) => {
      const isChecked = pluginManualState.selectedBundleIds.has(plugin.id);
      if (isChecked) checkedStarterCount += 1;

      const row = document.createElement('div');
      row.className = `starter-check-row${pluginManualState.focusedStarterId === plugin.id ? ' is-focused' : ''}`;

      const cb = document.createElement('input');
      cb.type = 'checkbox';
      cb.className = 'starter-check-box';
      cb.checked = isChecked;
      cb.setAttribute('aria-label', `勾选 ${plugin.name}`);
      cb.addEventListener('click', (e) => e.stopPropagation());
      cb.addEventListener('change', () => {
        pluginManualState.focusedStarterId = plugin.id;
        toggleBundleSelection(plugin.id);
      });

      const info = document.createElement('div');
      info.className = 'starter-check-info';
      const nameEl = document.createElement('span');
      nameEl.className = 'starter-check-name';
      nameEl.textContent = plugin.name;
      const subEl = document.createElement('span');
      subEl.className = 'starter-check-sub';
      subEl.textContent = plugin.headline;
      info.append(nameEl, subEl);

      row.append(cb, info);
      row.addEventListener('click', () => {
        pluginManualState.focusedStarterId = plugin.id;
        renderStarterDialog();
      });
      listWrap.appendChild(row);
    });

    const allStarterChecked = checkedStarterCount === starterPlugins.length;
    if (toggleAllBtn) {
      toggleAllBtn.textContent = allStarterChecked ? '取消全选' : '全选 5 款推荐';
    }
    const totalSelected = pluginManualState.selectedBundleIds.size;
    if (copyGuideBtn) {
      copyGuideBtn.textContent =
        totalSelected > 0 ? `复制已选套装启用指引（${totalSelected} 款）` : '请至少勾选 1 款组件';
      copyGuideBtn.disabled = totalSelected === 0;
    }
    renderStarterPreview();
  }

  function openStarterBundleDialog() {
    const dialog = document.getElementById('starter-bundle-dialog');
    if (!dialog) return;
    renderStarterDialog();
    if (!dialog.open && typeof dialog.showModal === 'function') {
      dialog.showModal();
    }
  }

  function jumpToAllPluginsManual() {
    setPluginFilter('all');
    const sec = document.getElementById('plugins');
    if (sec) {
      sec.scrollIntoView({ behavior: prefersReducedMotion() ? 'auto' : 'smooth', block: 'start' });
    }
  }

  function buildSelectedBundleGuideText() {
    const selectedPlugins = OFFICIAL_PLUGINS.filter((p) => pluginManualState.selectedBundleIds.has(p.id));
    const lines = [
      `EdgeDeck 官方插件推荐清单（已选 ${selectedPlugins.length} 款 · 零 TCC 权限打扰）`,
      '',
      ...selectedPlugins.map((p, i) => `${i + 1}. ${p.name} (${p.id}) — ${p.headline}`),
      '',
      '在 macOS 版 EdgeDeck 中一键启用：',
      '1. 打开右侧甲板底部「插件市场」→ 点击顶部「新手推荐套装」；',
      '2. 保持勾选所需组件，点击「安装并启用已选」即可自动记录官方 SHA-256 指纹并生效。',
    ];
    return lines.join('\n');
  }

  function setupPluginManualAndStarterDialog() {
    renderPluginManualStream();

    document.querySelectorAll('[data-plugin-filter]').forEach((btn) => {
      btn.addEventListener('click', () => {
        setPluginFilter(btn.dataset.pluginFilter || 'starter');
      });
    });

    const expandBtn = document.getElementById('plugin-manual-expand-btn');
    if (expandBtn) {
      expandBtn.addEventListener('click', () => setPluginFilter('all'));
    }

    document.querySelectorAll('[data-open-starter-bundle]').forEach((btn) => {
      btn.addEventListener('click', openStarterBundleDialog);
    });

    const dialog = document.getElementById('starter-bundle-dialog');
    const closeBtn = document.getElementById('starter-dialog-close');
    const toggleAllBtn = document.getElementById('starter-toggle-all-btn');
    const browseAllBtn = document.getElementById('starter-browse-all-btn');
    const copyGuideBtn = document.getElementById('starter-copy-guide-btn');

    if (closeBtn && dialog) {
      closeBtn.addEventListener('click', () => dialog.close());
    }
    if (dialog) {
      dialog.addEventListener('click', (e) => {
        if (e.target === dialog) dialog.close();
      });
    }
    if (toggleAllBtn) {
      toggleAllBtn.addEventListener('click', () => {
        const allChecked = STARTER_PLUGIN_IDS.every((id) => pluginManualState.selectedBundleIds.has(id));
        if (allChecked) {
          STARTER_PLUGIN_IDS.forEach((id) => pluginManualState.selectedBundleIds.delete(id));
        } else {
          STARTER_PLUGIN_IDS.forEach((id) => pluginManualState.selectedBundleIds.add(id));
        }
        renderPluginManualStream();
        renderStarterDialog();
      });
    }
    if (browseAllBtn && dialog) {
      browseAllBtn.addEventListener('click', () => {
        dialog.close();
        jumpToAllPluginsManual();
      });
    }
    if (copyGuideBtn) {
      copyGuideBtn.addEventListener('click', () => {
        if (pluginManualState.selectedBundleIds.size === 0) return;
        copyText(buildSelectedBundleGuideText(), copyGuideBtn);
      });
    }
  }

  function init() {
    bindEvents();
    setupDragFling();
    setupWidgets();
    setupPluginManualAndStarterDialog();
    setSkin('obsidian', { announce: false });
    setSurface('cards', { announce: false });
    setLiveSide('right', { announce: false });
    updatePeekAndVisibility();
    requestAnimationFrame(refreshAllPanels);
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
})();
