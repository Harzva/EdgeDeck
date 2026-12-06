'use strict';

// On-demand Taskline Bridge Workbench UI (zero background polling timers).
const els = {
  badge: document.getElementById('status-badge'),
  meta: document.getElementById('meta-line'),
  warning: document.getElementById('warning-line'),
  feedback: document.getElementById('feedback-line'),
  todo: document.getElementById('kpi-todo'),
  progress: document.getElementById('kpi-progress'),
  done: document.getElementById('kpi-done'),
  agents: document.getElementById('kpi-agents'),
  agentsMeta: document.getElementById('agents-meta'),
  agentsList: document.getElementById('agents-list'),
  tasksList: document.getElementById('tasks-list'),
  addForm: document.getElementById('add-form'),
  taskInput: document.getElementById('task-input'),
  targetSelect: document.getElementById('target-select'),
  btnAdd: document.getElementById('btn-add'),
  btnRefresh: document.getElementById('btn-refresh'),
  btnOpenApp: document.getElementById('btn-open-app'),
  searchInput: document.getElementById('search-input'),
  tabs: Array.from(document.querySelectorAll('.tab')),
};

let currentSnapshot = null;
let currentFilter = 'active';
let searchQuery = '';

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

function renderAgents(agents, status) {
  clearChildren(els.agentsList);
  els.agentsMeta.textContent = status === 'default' ? '使用内置 Codex 默认预设' : `共 ${agents.length} 个`;
  for (const agent of agents) {
    const card = document.createElement('article');
    card.className = 'agent-card';
    const head = document.createElement('div');
    head.className = 'agent-head';
    const name = document.createElement('span');
    name.className = 'agent-name';
    name.textContent = agent.name;
    head.appendChild(name);
    head.appendChild(makeChip(agent.isBuiltin ? '默认预设' : '自定义', agent.isBuiltin ? null : 'ok'));
    const cmd = document.createElement('code');
    cmd.className = 'agent-cmd';
    cmd.textContent = agent.commandPreview;
    cmd.title = agent.commandPreview;
    card.appendChild(head);
    card.appendChild(cmd);
    els.agentsList.appendChild(card);
  }
}

function filteredTasks(tasks) {
  const q = searchQuery.trim().toLowerCase();
  return tasks.filter((t) => {
    if (currentFilter === 'active' && t.state === '完成') return false;
    if (currentFilter === 'done' && t.state !== '完成') return false;
    if (currentFilter === 'resources' && t.resourceCount === 0) return false;
    if (!q) return true;
    const hay = `${t.title} ${t.preview} ${t.agent || ''} ${t.targetAppName || ''}`.toLowerCase();
    return hay.includes(q);
  });
}

function renderTasks(tasks) {
  clearChildren(els.tasksList);
  const visible = filteredTasks(tasks);
  if (!visible.length) {
    const empty = document.createElement('div');
    empty.className = 'empty-state';
    empty.textContent = '当前筛选下暂无任务卡片。';
    els.tasksList.appendChild(empty);
    return;
  }
  for (const task of visible) {
    const card = document.createElement('article');
    card.className = 'task-card';
    const top = document.createElement('div');
    top.className = 'task-top';
    const title = document.createElement('div');
    title.className = 'task-title';
    title.textContent = task.title;
    const tone = task.state === '进行中' ? 'ok' : null;
    top.appendChild(title);
    top.appendChild(makeChip(task.state, tone));
    card.appendChild(top);

    const meta = document.createElement('div');
    meta.className = 'task-meta';
    if (task.agent) meta.appendChild(makeChip(`Agent: ${task.agent}`, 'ok'));
    else if (task.targetAppName) meta.appendChild(makeChip(task.targetAppName));
    else meta.appendChild(makeChip('公共待办'));
    if (task.hasThread) meta.appendChild(makeChip('已绑定 Codex 对话'));
    for (const res of task.resources || []) {
      const label = res.exists ? `${res.typeLabel} · ${res.displayName}` : `缺失 · ${res.displayName}`;
      meta.appendChild(makeChip(label, res.exists ? null : 'warn'));
    }
    if (task.createdISO) {
      const timeSpan = document.createElement('span');
      timeSpan.textContent = task.createdISO.replace('T', ' ').slice(0, 16);
      meta.appendChild(timeSpan);
    }
    card.appendChild(meta);
    els.tasksList.appendChild(card);
  }
}

function renderSnapshot(snap) {
  currentSnapshot = snap;
  const c = snap.counts;
  els.todo.textContent = String(c.todo);
  els.progress.textContent = String(c.inProgress);
  els.done.textContent = String(c.done);
  els.agents.textContent = String(snap.agents.length);

  const corrupt = snap.tasksStatus === 'corrupt' || snap.agentsStatus === 'corrupt';
  els.badge.textContent = corrupt ? '熔断保护' : snap.tasksStatus === 'missing' ? '未初始化' : `${c.todo + c.inProgress} 待处理`;
  els.badge.dataset.tone = corrupt ? 'warn' : c.todo + c.inProgress > 0 ? 'ok' : 'muted';
  els.meta.textContent = `${snap.dataDir} · 更新于 ${snap.updatedAt.slice(11, 19)}`;
  els.btnAdd.disabled = snap.tasksStatus === 'corrupt';

  if (snap.warnings && snap.warnings.length > 0) {
    els.warning.textContent = snap.warnings.join(' ');
    els.warning.hidden = false;
  } else {
    els.warning.hidden = true;
  }
  renderAgents(snap.agents, snap.agentsStatus);
  renderTasks(snap.tasks);
}

async function refresh() {
  els.btnRefresh.disabled = true;
  try {
    const snap = await invokeAction('full-snapshot');
    renderSnapshot(snap);
  } catch (err) {
    showFeedback(String(err && err.message ? err.message : err), 'warn');
  } finally {
    els.btnRefresh.disabled = false;
  }
}

els.btnRefresh.addEventListener('click', refresh);
els.btnOpenApp.addEventListener('click', async () => {
  try {
    const res = await invokeAction('open-taskline');
    showFeedback(res.message || '已请求打开 Taskline', res.ok ? 'muted' : 'warn');
  } catch (err) {
    showFeedback(String(err && err.message ? err.message : err), 'warn');
  }
});

els.addForm.addEventListener('submit', async (ev) => {
  ev.preventDefault();
  const text = els.taskInput.value.trim();
  if (!text) return;
  els.btnAdd.disabled = true;
  try {
    const res = await invokeAction('add-task', { text, target: els.targetSelect.value });
    if (res.ok) {
      els.taskInput.value = '';
      showFeedback(res.message || '已挂入 Taskline', 'muted');
      await refresh();
    } else {
      showFeedback(res.error || '写入被拒绝', 'warn');
    }
  } catch (err) {
    showFeedback(String(err && err.message ? err.message : err), 'warn');
  } finally {
    els.btnAdd.disabled = Boolean(currentSnapshot && currentSnapshot.tasksStatus === 'corrupt');
  }
});

els.searchInput.addEventListener('input', () => {
  searchQuery = els.searchInput.value;
  if (currentSnapshot) renderTasks(currentSnapshot.tasks);
});

for (const tab of els.tabs) {
  tab.addEventListener('click', () => {
    currentFilter = tab.dataset.filter || 'active';
    for (const other of els.tabs) other.classList.toggle('is-active', other === tab);
    if (currentSnapshot) renderTasks(currentSnapshot.tasks);
  });
}

refresh();
