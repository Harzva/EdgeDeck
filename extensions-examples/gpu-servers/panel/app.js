'use strict';

// On-demand GPU & SSH Servers Workbench UI (zero background polling).
const els = {
  badge: document.getElementById('status-badge'),
  meta: document.getElementById('meta-line'),
  warning: document.getElementById('warning-line'),
  feedback: document.getElementById('feedback-line'),
  kpiOnline: document.getElementById('kpi-online'),
  kpiGpus: document.getElementById('kpi-gpus'),
  kpiTemp: document.getElementById('kpi-temp'),
  kpiSource: document.getElementById('kpi-source'),
  serversList: document.getElementById('servers-list'),
  btnRefresh: document.getElementById('btn-refresh'),
  tabs: Array.from(document.querySelectorAll('.tab')),
};

let currentSnapshot = null;
let currentFilter = 'all';

function getBridge() {
  return window.edgedeck || window.harvis || null;
}

async function invokeAction(action, params) {
  const api = getBridge();
  if (!api || typeof api.invoke !== 'function') {
    throw new Error('请在 EdgeDeck 或 HarvisBar 扩展工作台内打开本页面。');
  }
  return api.invoke(action, params || {});
}

function showFeedback(text, tone) {
  if (!text) {
    els.feedback.hidden = true;
    return;
  }
  els.feedback.textContent = text;
  els.feedback.dataset.tone = tone || 'muted';
  els.feedback.hidden = false;
}

function clearChildren(node) {
  while (node.firstChild) node.removeChild(node.firstChild);
}

function makeChip(text, tone) {
  const span = document.createElement('span');
  span.className = 'chip';
  if (tone) span.dataset.tone = tone;
  span.textContent = text;
  return span;
}

function makeBar(pct, tone) {
  const track = document.createElement('div');
  track.className = 'bar-track';
  const fill = document.createElement('div');
  fill.className = 'bar-fill';
  fill.style.width = `${Math.max(0, Math.min(100, Math.round(pct)))}%`;
  if (tone) fill.dataset.tone = tone;
  track.appendChild(fill);
  return track;
}

function renderGpuMetrics(card, gpus) {
  for (const gpu of gpus) {
    const block = document.createElement('div');
    block.className = 'metric-block';

    const util = Number(gpu.utilizationPct || 0);
    const used = Number(gpu.memoryUsedMiB || 0);
    const total = Number(gpu.memoryTotalMiB || 0);
    const temp = Number(gpu.temperatureC || 0);
    const vramPct = total > 0 ? (used / total) * 100 : 0;

    const head = document.createElement('div');
    head.className = 'metric-row';
    const nameEl = document.createElement('strong');
    nameEl.textContent = gpu.name || 'NVIDIA GPU';
    const tempChip = makeChip(`${temp}°C`, temp >= 82 ? 'error' : temp >= 70 ? 'warn' : 'ok');
    head.appendChild(nameEl);
    head.appendChild(tempChip);
    block.appendChild(head);

    const utilRow = document.createElement('div');
    utilRow.className = 'metric-row';
    const uLeft = document.createElement('span');
    uLeft.className = 'metric-muted';
    uLeft.textContent = 'GPU 利用率';
    const uRight = document.createElement('span');
    uRight.textContent = `${util}%`;
    utilRow.appendChild(uLeft);
    utilRow.appendChild(uRight);
    block.appendChild(utilRow);
    block.appendChild(makeBar(util, util >= 85 ? 'warn' : 'ok'));

    const memRow = document.createElement('div');
    memRow.className = 'metric-row';
    const mLeft = document.createElement('span');
    mLeft.className = 'metric-muted';
    mLeft.textContent = '显存 (VRAM)';
    const mRight = document.createElement('span');
    mRight.textContent = `${(used / 1024).toFixed(1)} / ${(total / 1024).toFixed(1)} GiB (${Math.round(vramPct)}%)`;
    memRow.appendChild(mLeft);
    memRow.appendChild(mRight);
    block.appendChild(memRow);
    block.appendChild(makeBar(vramPct, vramPct >= 88 ? 'error' : vramPct >= 75 ? 'warn' : null));

    card.appendChild(block);
  }
}

function renderHostMetrics(card, srv) {
  const block = document.createElement('div');
  block.className = 'metric-block';

  const loadStr = srv.loadAvg ? srv.loadAvg.map((x) => Number(x).toFixed(2)).join(' / ') : '—';
  const loadRow = document.createElement('div');
  loadRow.className = 'metric-row';
  const lLeft = document.createElement('span');
  lLeft.className = 'metric-muted';
  lLeft.textContent = 'CPU Load (1/5/15m)';
  const lRight = document.createElement('span');
  lRight.textContent = loadStr;
  loadRow.appendChild(lLeft);
  loadRow.appendChild(lRight);
  block.appendChild(loadRow);

  if (srv.memUsedMiB != null && srv.memTotalMiB) {
    const pct = (srv.memUsedMiB / srv.memTotalMiB) * 100;
    const memRow = document.createElement('div');
    memRow.className = 'metric-row';
    const mLeft = document.createElement('span');
    mLeft.className = 'metric-muted';
    mLeft.textContent = '系统内存';
    const mRight = document.createElement('span');
    mRight.textContent = `${(srv.memUsedMiB / 1024).toFixed(1)} / ${(srv.memTotalMiB / 1024).toFixed(1)} GiB`;
    memRow.appendChild(mLeft);
    memRow.appendChild(mRight);
    block.appendChild(memRow);
    block.appendChild(makeBar(pct, pct >= 88 ? 'warn' : 'ok'));
  }
  card.appendChild(block);
}

function filteredServers(servers) {
  return servers.filter((srv) => {
    if (currentFilter === 'online') return Boolean(srv.online);
    if (currentFilter === 'gpu') return srv.role === 'gpu' || (srv.gpus && srv.gpus.length > 0);
    return true;
  });
}

function renderServers(snap) {
  clearChildren(els.serversList);
  const visible = filteredServers(snap.servers || []);
  if (!visible.length) {
    const empty = document.createElement('div');
    empty.className = 'empty-state';
    empty.textContent = '当前筛选下暂无服务器节点。';
    els.serversList.appendChild(empty);
    return;
  }

  for (const srv of visible) {
    const card = document.createElement('article');
    card.className = 'server-card';

    const top = document.createElement('div');
    top.className = 'server-top';
    const ident = document.createElement('div');
    ident.className = 'server-ident';
    const dot = document.createElement('span');
    dot.className = 'dot';
    dot.dataset.state = srv.online ? 'online' : srv.status === 'offline' ? 'offline' : 'muted';
    const nameWrap = document.createElement('div');
    const nameEl = document.createElement('div');
    nameEl.className = 'server-name';
    nameEl.textContent = srv.name;
    const aliasEl = document.createElement('div');
    aliasEl.className = 'server-alias';
    aliasEl.textContent = `ssh ${srv.sshAlias}`;
    nameWrap.appendChild(nameEl);
    nameWrap.appendChild(aliasEl);
    ident.appendChild(dot);
    ident.appendChild(nameWrap);
    top.appendChild(ident);

    const sshBtn = document.createElement('button');
    sshBtn.type = 'button';
    sshBtn.className = 'btn-text';
    sshBtn.textContent = 'SSH 终端';
    sshBtn.disabled = !snap.configured;
    sshBtn.addEventListener('click', async () => {
      sshBtn.disabled = true;
      try {
        const res = await invokeAction('open-ssh', { alias: srv.sshAlias });
        showFeedback(res.message || `已请求连接 ${srv.sshAlias}`, res.ok ? 'ok' : 'warn');
      } catch (err) {
        showFeedback(String(err && err.message ? err.message : err), 'warn');
      } finally {
        sshBtn.disabled = !snap.configured;
      }
    });
    top.appendChild(sshBtn);
    card.appendChild(top);

    const chips = document.createElement('div');
    chips.className = 'chip-row';
    if (srv.online) {
      chips.appendChild(makeChip(`在线 · ${srv.latencyMs != null ? `${srv.latencyMs}ms` : 'OK'}`, 'ok'));
      if (srv.os) chips.appendChild(makeChip(srv.os));
    } else if (!snap.configured) {
      chips.appendChild(makeChip('示例模板'));
    } else if (!srv.enabled) {
      chips.appendChild(makeChip('已禁用'));
    } else {
      chips.appendChild(makeChip(srv.error || '离线', 'error'));
    }
    for (const tag of srv.tags || []) chips.appendChild(makeChip(tag));
    card.appendChild(chips);

    if (srv.online) {
      if (srv.gpus && srv.gpus.length > 0) {
        renderGpuMetrics(card, srv.gpus);
      } else {
        renderHostMetrics(card, srv);
      }
    }
    els.serversList.appendChild(card);
  }
}

function renderSnapshot(snap) {
  currentSnapshot = snap;
  const c = snap.counts || { total: 0, enabled: 0, online: 0, gpuCount: 0 };
  els.kpiOnline.textContent = snap.configured ? `${c.online}/${c.enabled}` : '未配置';
  els.kpiGpus.textContent = String(c.gpuCount || 0);

  let maxTemp = null;
  for (const srv of snap.servers || []) {
    for (const g of srv.gpus || []) {
      if (maxTemp === null || g.temperatureC > maxTemp) maxTemp = g.temperatureC;
    }
  }
  els.kpiTemp.textContent = maxTemp !== null ? `${maxTemp}°C` : '—';
  els.kpiSource.textContent = !snap.configured ? '示例配置' : snap.fromCache ? '60s 缓存' : '实时 SSH';

  if (!snap.configured) {
    els.badge.textContent = '待配置';
    els.badge.dataset.tone = 'muted';
  } else if (c.online === c.enabled && c.enabled > 0) {
    els.badge.textContent = `${c.online}/${c.enabled} 在线`;
    els.badge.dataset.tone = 'ok';
  } else if (c.online > 0) {
    els.badge.textContent = `${c.online}/${c.enabled} 在线`;
    els.badge.dataset.tone = 'warn';
  } else {
    els.badge.textContent = `0/${c.enabled} 离线`;
    els.badge.dataset.tone = 'error';
  }

  const ts = (snap.updatedAt || '').slice(11, 19);
  els.meta.textContent = `${snap.configPath || 'config/servers.json'} · 更新于 ${ts}`;

  if (snap.warnings && snap.warnings.length > 0) {
    els.warning.textContent = snap.warnings.join(' ');
    els.warning.hidden = false;
  } else {
    els.warning.hidden = true;
  }
  renderServers(snap);
}

async function loadSnapshot(actionName) {
  els.btnRefresh.disabled = true;
  try {
    const snap = await invokeAction(actionName);
    renderSnapshot(snap);
  } catch (err) {
    showFeedback(String(err && err.message ? err.message : err), 'warn');
  } finally {
    els.btnRefresh.disabled = false;
  }
}

els.btnRefresh.addEventListener('click', () => {
  showFeedback('', 'muted');
  loadSnapshot('refresh-all');
});

for (const tab of els.tabs) {
  tab.addEventListener('click', () => {
    currentFilter = tab.dataset.filter || 'all';
    for (const other of els.tabs) other.classList.toggle('is-active', other === tab);
    if (currentSnapshot) renderServers(currentSnapshot);
  });
}

loadSnapshot('full-snapshot');
