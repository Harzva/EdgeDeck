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
    { id: 'surface-hairline', title: '切换极简三线框表面（Hairline）', sub: '1px 物理分隔线 + 2pt 左侧强调色锚条', kbd: '三线', run: () => setSurface('hairline') },
    { id: 'surface-cards', title: '切换卡片容器表面（Cards）', sub: '同心圆玻璃卡片分层布局', kbd: '卡片', run: () => setSurface('cards') },
    { id: 'skin-cyber', title: '切换皮肤：Cyber Neon 赛博霓虹', sub: '高对比电光青晶 + 液态高光', kbd: '皮肤', run: () => setSkin('cyber-neon') },
    { id: 'skin-porcelain', title: '切换皮肤：Porcelain 素瓷浅色', sub: '明亮通透，适配浅色桌面壁纸', kbd: '浅色', run: () => setSkin('porcelain') },
    { id: 'skin-obsidian', title: '切换皮肤：Obsidian 曜石纯黑', sub: '与屏幕物理边框自然融为一体', kbd: '深色', run: () => setSkin('obsidian') },
    { id: 'dock-top', title: '停靠到顶部三栏甲板', sub: '自动切换为水平三栏工作台', kbd: '顶部', run: () => setLiveSide('top', { animate: true, ensureVisible: true }) },
    { id: 'dock-left', title: '停靠到屏幕左侧', sub: '镜像贴边建筑曲线窄轨', kbd: '左侧', run: () => setLiveSide('left', { animate: true, ensureVisible: true }) },
    { id: 'dock-right', title: '停靠到屏幕右侧', sub: '默认右手侧贴边窄轨', kbd: '右侧', run: () => setLiveSide('right', { animate: true, ensureVisible: true }) },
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

  function init() {
    bindEvents();
    setupDragFling();
    setupWidgets();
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
