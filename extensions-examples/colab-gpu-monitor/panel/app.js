'use strict';

// On-demand Colab GPU Monitor Workbench UI (zero background polling).
const els = {
  badge: document.getElementById('status-badge'),
  meta: document.getElementById('meta-line'),
  warning: document.getElementById('warning-line'),
  feedback: document.getElementById('feedback-line'),
  confirmBar: document.getElementById('confirm-bar'),
  confirmText: document.getElementById('confirm-text'),
  btnConfirmCancel: document.getElementById('btn-confirm-cancel'),
  btnConfirmGo: document.getElementById('btn-confirm-go'),
  btnTerminate: document.getElementById('btn-terminate'),
  btnRefresh: document.getElementById('btn-refresh'),
  kpiActive: document.getElementById('kpi-active'),
  kpiResidue: document.getElementById('kpi-residue'),
  kpiBalance: document.getElementById('kpi-balance'),
  kpiRate: document.getElementById('kpi-rate'),
  sessionsMeta: document.getElementById('sessions-meta'),
  sessionsList: document.getElementById('sessions-list'),
};

let currentSnapshot = null;
let pendingTargetSession = null;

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

function openConfirmBar(sessionName) {
  pendingTargetSession = sessionName || null;
  if (pendingTargetSession) {
    els.confirmText.textContent = `确认立即停止会话「${pendingTargetSession}」并释放云端 GPU？`;
  } else {
    const count = currentSnapshot ? currentSnapshot.activeCount : 0;
    els.confirmText.textContent = `确认立即停止全部 ${count} 个活跃 Colab 会话并核验零残留？`;
  }
  els.confirmBar.hidden = false;
}

function closeConfirmBar() {
  pendingTargetSession = null;
  els.confirmBar.hidden = true;
}

function renderGpuBlock(gpu) {
  const block = document.createElement('div');
  block.className = 'gpu-block';

  const head = document.createElement('div');
  head.className = 'gpu-head';
  const left = document.createElement('span');
  left.textContent = gpu.name || 'GPU';
  const right = document.createElement('span');
  const util = Number(gpu.utilizationPct || 0);
  const used = Number(gpu.memoryUsedMiB || 0);
  const total = Number(gpu.memoryTotalMiB || 0);
  const temp = Number(gpu.temperatureC || 0);
  right.textContent = `利用率 ${util}% · 显存 ${used}/${total} MiB · ${temp}°C`;
  head.appendChild(left);
  head.appendChild(right);

  const track = document.createElement('div');
  track.className = 'bar-track';
  const fill = document.createElement('div');
  fill.className = 'bar-fill';
  const pct = total > 0 ? Math.min(100, Math.round((used / total) * 100)) : Math.min(100, util);
  fill.style.width = `${pct}%`;
  if (pct >= 80) fill.dataset.tone = 'warn';
  track.appendChild(fill);

  block.appendChild(head);
  block.appendChild(track);
  return block;
}

function renderSessions(sessions) {
  clearChildren(els.sessionsList);
  if (!sessions || sessions.length === 0) {
    const box = document.createElement('div');
    box.className = 'empty-state';
    const title = document.createElement('p');
    title.className = 'empty-title';
    title.textContent = '当前无活跃 Colab GPU 会话 · 零算力扣费';
    const sub = document.createElement('p');
    sub.className = 'empty-sub';
    sub.textContent = '本面板仅按需核验，绝不自动拉起 VM；点击右上角「刷新云端状态」可重新复核。';
    box.appendChild(title);
    box.appendChild(sub);
    els.sessionsList.appendChild(box);
    return;
  }

  for (const sess of sessions) {
    const card = document.createElement('article');
    card.className = 'session-card';

    const top = document.createElement('div');
    top.className = 'session-top';
    const titleWrap = document.createElement('div');
    titleWrap.className = 'session-title';
    const nameEl = document.createElement('span');
    nameEl.textContent = sess.orphaned ? '孤立云端会话（无本地记录）' : sess.name;
    titleWrap.appendChild(nameEl);
    titleWrap.appendChild(makeChip(sess.hardware || 'GPU', 'warn'));
    titleWrap.appendChild(makeChip(sess.shape || 'STANDARD'));
    top.appendChild(titleWrap);

    if (!sess.orphaned) {
      const stopBtn = document.createElement('button');
      stopBtn.type = 'button';
      stopBtn.className = 'btn-text';
      stopBtn.textContent = '停止此会话';
      stopBtn.addEventListener('click', () => openConfirmBar(sess.name));
      top.appendChild(stopBtn);
    }
    card.appendChild(top);

    const meta = document.createElement('div');
    meta.className = 'session-meta';
    if (sess.endpoint) meta.appendChild(makeChip(`端点 ${sess.endpoint}`));
    if (sess.variant) meta.appendChild(makeChip(sess.variant));
    if (sess.status) meta.appendChild(makeChip(sess.status));
    if (sess.lastExecution) meta.appendChild(makeChip(`上次执行 ${sess.lastExecution}`));
    card.appendChild(meta);

    for (const gpu of sess.gpus || []) {
      card.appendChild(renderGpuBlock(gpu));
    }
    els.sessionsList.appendChild(card);
  }
}

function renderSnapshot(snap) {
  currentSnapshot = snap;
  closeConfirmBar();

  const count = Number(snap.activeCount || 0);
  const zero = Boolean(snap.zeroResidue);
  els.kpiActive.textContent = String(count);
  els.kpiActive.dataset.tone = zero ? 'ok' : 'warn';

  els.kpiResidue.textContent = zero ? '零扣费' : '计费中';
  els.kpiResidue.dataset.tone = zero ? 'ok' : 'warn';

  if (snap.usage && snap.usage.balanceUnits != null) {
    els.kpiBalance.textContent = `${Number(snap.usage.balanceUnits).toFixed(1)} CU`;
  } else {
    els.kpiBalance.textContent = '—';
  }
  if (snap.usage && snap.usage.usageRatePerHour != null) {
    els.kpiRate.textContent = `${Number(snap.usage.usageRatePerHour).toFixed(2)}/hr`;
  } else {
    els.kpiRate.textContent = zero ? '0.00/hr' : '—';
  }

  els.badge.textContent = zero ? '零残留' : `${count} 运行中`;
  els.badge.dataset.tone = zero ? 'ok' : 'warn';
  const timeStr = (snap.updatedAt || '').slice(11, 19);
  const srvLabel = snap.serverStatus === 'ok' ? '已核验云端' : `本地回退（${snap.serverStatus}）`;
  els.meta.textContent = `${snap.sessionsFile || '~/.config/colab-cli/sessions.json'} · ${srvLabel} · ${timeStr}`;

  els.btnTerminate.hidden = count === 0;
  els.sessionsMeta.textContent = zero ? '已确认零残留' : `检测到 ${count} 个活跃算力分配`;

  if (snap.warnings && snap.warnings.length > 0) {
    els.warning.textContent = snap.warnings.join(' ');
    els.warning.hidden = false;
  } else {
    els.warning.hidden = true;
  }
  renderSessions(snap.sessions || []);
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

els.btnTerminate.addEventListener('click', () => openConfirmBar(null));
els.btnConfirmCancel.addEventListener('click', closeConfirmBar);

els.btnConfirmGo.addEventListener('click', async () => {
  els.btnConfirmGo.disabled = true;
  try {
    const payload = pendingTargetSession
      ? { confirm: true, session: pendingTargetSession }
      : { confirm: true };
    const res = await invokeAction('terminate-all', payload);
    showFeedback(res.message || '停机操作已返回', res.ok ? 'ok' : 'warn');
    if (res.snapshot) {
      renderSnapshot(res.snapshot);
    } else {
      await loadSnapshot('full-snapshot');
    }
  } catch (err) {
    showFeedback(String(err && err.message ? err.message : err), 'warn');
  } finally {
    els.btnConfirmGo.disabled = false;
  }
});

loadSnapshot('full-snapshot');
