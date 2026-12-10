const form = document.querySelector('#directory-form');
const input = document.querySelector('#paths');
const add = document.querySelector('#add');
const retry = document.querySelector('#retry');
const message = document.querySelector('#message');
const empty = document.querySelector('#empty');
const list = document.querySelector('#roots');

function showMessage(text, isError = false) {
  message.textContent = text;
  message.dataset.error = String(isError);
}

function renderRoots(roots) {
  list.replaceChildren(...roots.map(path => {
    const row = document.createElement('li');
    row.textContent = path;
    return row;
  }));
  list.hidden = roots.length === 0;
  empty.hidden = roots.length !== 0;
  empty.textContent = '暂无授权目录。';
}

async function invoke(action, params = {}) {
  add.disabled = retry.disabled = input.readOnly = true;
  if (action !== 'status') showMessage('正在更新 DevSpace…');
  try {
    const result = await window.edgedeck.invoke(action, params);
    renderRoots(result.roots);
    if (result.message) showMessage(result.message, result.activated === false);
    if (typeof result.activated === 'boolean') retry.hidden = result.activated;
    return result;
  } catch (error) {
    showMessage(error.message || String(error), true);
    if (action === 'status') empty.hidden = true;
    return null;
  } finally {
    add.disabled = retry.disabled = input.readOnly = false;
  }
}

form.addEventListener('submit', async event => {
  event.preventDefault();
  if (!input.value.trim() || add.disabled) return;
  const result = await invoke('add-roots', { text: input.value });
  if (result) {
    input.value = '';
    input.focus();
  }
});

input.addEventListener('keydown', event => {
  if (event.key === 'Enter' && (event.metaKey || event.ctrlKey) && !event.isComposing) {
    event.preventDefault();
    if (!add.disabled) form.requestSubmit();
  }
});

retry.addEventListener('click', () => invoke('reload'));
invoke('status');
