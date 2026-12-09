(() => {
  const REPO_BLOB = "https://github.com/Harzva/EdgeDeck/blob/main/docs/";
  const DOCS = {
    user: {
      file: "./USER-GUIDE.md",
      raw: REPO_BLOB + "USER-GUIDE.md",
      badge: "USER GUIDE",
      title: "EdgeDeck 使用者文档",
      pill: "面向 macOS 用户 · 30 秒拼装与全功能手册",
      altKey: "dev",
      altLabel: "阅读开发者文档 →",
    },
    dev: {
      file: "./DEVELOPER-GUIDE.md",
      raw: REPO_BLOB + "DEVELOPER-GUIDE.md",
      badge: "DEVELOPER GUIDE",
      title: "EdgeDeck 开发者文档",
      pill: "面向贡献者与插件作者 · MicroShell-RS 工程与协议契约",
      altKey: "user",
      altLabel: "返回使用者文档 →",
    },
    agent: {
      file: "./AGENT-GUIDE.md",
      raw: REPO_BLOB + "AGENT-GUIDE.md",
      badge: "AGENT GUIDE",
      title: "EdgeDeck Agent 指南",
      pill: "面向 AI Coding Agent · 免编译扩展与皮肤极速契约",
      altKey: "dev",
      altLabel: "阅读完整开发者文档 →",
    },
    registry: {
      file: "./PLUGIN-REGISTRY-PROTOCOL.md",
      raw: REPO_BLOB + "PLUGIN-REGISTRY-PROTOCOL.md",
      badge: "REGISTRY v1",
      title: "EdgeDeck 插件注册表协议 v1",
      pill: "独立单插件发布 · SHA-256 / treeSha256 / Ed25519",
      altKey: "dev",
      altLabel: "返回开发者文档 →",
    },
  };

  const FILE_TO_DOC = {
    "USER-GUIDE.md": "user",
    "DEVELOPER-GUIDE.md": "dev",
    "AGENT-GUIDE.md": "agent",
    "PLUGIN-REGISTRY-PROTOCOL.md": "registry",
  };

  const articleEl = document.getElementById("doc-article");
  const tocEl = document.getElementById("doc-toc");
  const mobileTocEl = document.getElementById("mobile-toc");
  const searchInput = document.getElementById("doc-search");
  const searchHitsEl = document.getElementById("search-hits");
  const rawLinkEl = document.getElementById("doc-raw-link");
  const badgeEl = document.getElementById("sidebar-badge");
  const pillEl = document.getElementById("doc-audience-pill");
  const altBtn = document.getElementById("doc-alt-btn");
  const toastEl = document.getElementById("docs-toast");

  let activeKey = "user";
  let currentHtml = "";
  let tocObserver = null;
  let toastTimer = null;

  function showToast(msg) {
    if (!toastEl) return;
    toastEl.textContent = msg;
    toastEl.classList.add("is-show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("is-show"), 1500);
  }

  function esc(str) {
    return str
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function renderInline(raw) {
    const codeTokens = [];
    let s = raw.replace(/`([^`]+)`/g, (_, code) => {
      const idx = codeTokens.push(`<code>${esc(code)}</code>`) - 1;
      return `\u0000CODE${idx}\u0000`;
    });
    s = esc(s);
    s = s.replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_, label, href) => {
      const cleanHref = href.trim();
      const base = cleanHref.split("#")[0].replace(/^\.\//, "");
      if (FILE_TO_DOC[base]) {
        return `<a href="?doc=${FILE_TO_DOC[base]}" data-doc-link="${FILE_TO_DOC[base]}">${label}</a>`;
      }
      if (/^https?:\/\//i.test(cleanHref)) {
        return `<a href="${cleanHref}" target="_blank" rel="noopener">${label}</a>`;
      }
      if (/^edgedeck:\/\//i.test(cleanHref) || cleanHref.startsWith("#")) {
        return `<a href="${cleanHref}">${label}</a>`;
      }
      return `<a href="${REPO_BLOB}${cleanHref.replace(/^\.\//, "")}" target="_blank" rel="noopener">${label}</a>`;
    });
    s = s.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    s = s.replace(/(^|[^\w*])\*([^*]+)\*(?!\*)/g, "$1<em>$2</em>");
    s = s.replace(/\u0000CODE(\d+)\u0000/g, (_, idx) => codeTokens[Number(idx)]);
    return s;
  }

  function renderMarkdown(md) {
    const lines = md.replace(/\r\n/g, "\n").split("\n");
    const out = [];
    const toc = [];
    let i = 0;
    let headingIdx = 0;

    const isTableSep = (line) => /^\s*\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$/.test(line || "");
    const splitRow = (line) => line.trim().replace(/^\|/, "").replace(/\|$/, "").split("|").map((c) => c.trim());

    while (i < lines.length) {
      const line = lines[i];

      if (!line.trim()) {
        i += 1;
        continue;
      }

      // Fenced code block
      const fence = line.match(/^```([\w.+-]*)\s*$/);
      if (fence) {
        const lang = fence[1] || "text";
        const buf = [];
        i += 1;
        while (i < lines.length && !/^```\s*$/.test(lines[i])) {
          buf.push(lines[i]);
          i += 1;
        }
        i += 1;
        out.push(
          `<div class="code-block"><div class="code-head"><span>${esc(lang)}</span><button type="button" class="code-copy">复制</button></div><pre><code>${esc(buf.join("\n"))}</code></pre></div>`
        );
        continue;
      }

      // Horizontal rule
      if (/^---+\s*$/.test(line)) {
        out.push("<hr />");
        i += 1;
        continue;
      }

      // Headings
      const h = line.match(/^(#{1,4})\s+(.+)$/);
      if (h) {
        const level = h[1].length;
        const rawText = h[2].trim();
        const plain = rawText.replace(/`([^`]+)`/g, "$1").replace(/\*\*([^*]+)\*\*/g, "$1").replace(/\[([^\]]+)\]\([^)]+\)/g, "$1");
        headingIdx += 1;
        const id = `sec-${headingIdx}`;
        if (level === 2 || level === 3) toc.push({ id, level, text: plain });
        out.push(`<h${level} id="${id}">${renderInline(rawText)}</h${level}>`);
        i += 1;
        continue;
      }

      // Blockquote
      if (/^>\s?/.test(line)) {
        const qLines = [];
        while (i < lines.length && /^>\s?/.test(lines[i])) {
          qLines.push(lines[i].replace(/^>\s?/, ""));
          i += 1;
        }
        out.push(`<blockquote><p>${qLines.map((l) => renderInline(l)).join("<br />")}</p></blockquote>`);
        continue;
      }

      // GFM Table
      if (line.includes("|") && isTableSep(lines[i + 1])) {
        const headers = splitRow(line);
        i += 2;
        const rows = [];
        while (i < lines.length && lines[i].includes("|") && lines[i].trim()) {
          rows.push(splitRow(lines[i]));
          i += 1;
        }
        const th = headers.map((c) => `<th>${renderInline(c)}</th>`).join("");
        const tb = rows
          .map((r) => `<tr>${headers.map((_, idx) => `<td>${renderInline(r[idx] || "")}</td>`).join("")}</tr>`)
          .join("");
        out.push(`<div class="table-wrap"><table><thead><tr>${th}</tr></thead><tbody>${tb}</tbody></table></div>`);
        continue;
      }

      // Unordered or task list
      if (/^\s*[-*]\s+/.test(line)) {
        const items = [];
        while (i < lines.length && /^\s*[-*]\s+/.test(lines[i])) {
          const rawItem = lines[i].replace(/^\s*[-*]\s+/, "");
          const task = rawItem.match(/^\[([ xX])\]\s+(.+)$/);
          if (task) {
            const checked = task[1].toLowerCase() === "x" ? " checked" : "";
            items.push(`<li class="is-task"><input type="checkbox"${checked} disabled /><span>${renderInline(task[2])}</span></li>`);
          } else {
            items.push(`<li>${renderInline(rawItem)}</li>`);
          }
          i += 1;
        }
        out.push(`<ul>${items.join("")}</ul>`);
        continue;
      }

      // Ordered list
      if (/^\s*\d+\.\s+/.test(line)) {
        const items = [];
        while (i < lines.length && /^\s*\d+\.\s+/.test(lines[i])) {
          items.push(`<li>${renderInline(lines[i].replace(/^\s*\d+\.\s+/, ""))}</li>`);
          i += 1;
        }
        out.push(`<ol>${items.join("")}</ol>`);
        continue;
      }

      // Paragraph
      const pLines = [];
      while (
        i < lines.length &&
        lines[i].trim() &&
        !/^(#{1,4}\s+|```|---+|>\s?|\s*[-*]\s+|\s*\d+\.\s+)/.test(lines[i]) &&
        !(lines[i].includes("|") && isTableSep(lines[i + 1]))
      ) {
        pLines.push(lines[i].trim());
        i += 1;
      }
      out.push(`<p>${renderInline(pLines.join(" "))}</p>`);
    }

    return { html: out.join("\n"), toc };
  }

  function setupTocObserver() {
    if (tocObserver) tocObserver.disconnect();
    const headings = Array.from(articleEl.querySelectorAll("h2[id], h3[id]"));
    if (!headings.length || !("IntersectionObserver" in window)) return;
    tocObserver = new IntersectionObserver(
      (entries) => {
        const visible = entries.find((e) => e.isIntersecting);
        if (!visible) return;
        const id = visible.target.id;
        document.querySelectorAll(".toc-link").forEach((a) => {
          a.classList.toggle("is-active", a.getAttribute("href") === `#${id}`);
        });
      },
      { rootMargin: "-80px 0px -72% 0px" }
    );
    headings.forEach((h) => tocObserver.observe(h));
  }

  function applySearchHighlight(query) {
    articleEl.innerHTML = currentHtml;
    const q = query.trim();
    if (!q) {
      if (searchHitsEl) searchHitsEl.hidden = true;
      setupTocObserver();
      return;
    }
    const lower = q.toLowerCase();
    const walker = document.createTreeWalker(articleEl, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        if (!node.parentElement || node.parentElement.closest("pre, code, button")) return NodeFilter.FILTER_REJECT;
        return node.nodeValue.toLowerCase().includes(lower) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT;
      },
    });
    const matches = [];
    let n;
    while ((n = walker.nextNode())) matches.push(n);

    let hitCount = 0;
    let firstMark = null;
    matches.forEach((textNode) => {
      const val = textNode.nodeValue;
      const frag = document.createDocumentFragment();
      let pos = 0;
      let idx = val.toLowerCase().indexOf(lower, pos);
      while (idx !== -1) {
        if (idx > pos) frag.appendChild(document.createTextNode(val.slice(pos, idx)));
        const mark = document.createElement("mark");
        mark.className = "doc-hit";
        mark.textContent = val.slice(idx, idx + q.length);
        if (!firstMark) firstMark = mark;
        frag.appendChild(mark);
        hitCount += 1;
        pos = idx + q.length;
        idx = val.toLowerCase().indexOf(lower, pos);
      }
      if (pos < val.length) frag.appendChild(document.createTextNode(val.slice(pos)));
      textNode.parentNode.replaceChild(frag, textNode);
    });

    if (searchHitsEl) {
      searchHitsEl.textContent = `${hitCount} 处`;
      searchHitsEl.hidden = false;
    }
    if (firstMark) firstMark.scrollIntoView({ behavior: "smooth", block: "center" });
    setupTocObserver();
  }

  async function loadDoc(key, pushUrl = true) {
    const meta = DOCS[key] || DOCS.user;
    activeKey = DOCS[key] ? key : "user";

    document.querySelectorAll(".doc-tab").forEach((btn) => {
      const on = btn.dataset.doc === activeKey;
      btn.classList.toggle("is-active", on);
      btn.setAttribute("aria-selected", String(on));
    });

    if (badgeEl) badgeEl.textContent = meta.badge;
    if (pillEl) pillEl.textContent = meta.pill;
    if (rawLinkEl) rawLinkEl.href = meta.raw;
    if (altBtn) {
      altBtn.dataset.doc = meta.altKey;
      altBtn.textContent = meta.altLabel;
    }
    document.title = `${meta.title} — EdgeDeck 文档中心`;

    if (pushUrl && window.history && window.history.replaceState) {
      const u = new URL(window.location.href);
      u.searchParams.set("doc", activeKey);
      window.history.replaceState(null, "", u.pathname + u.search);
    }

    if (searchInput) searchInput.value = "";
    if (searchHitsEl) searchHitsEl.hidden = true;
    articleEl.innerHTML = '<p class="loading-note">正在加载文档...</p>';

    try {
      const res = await fetch(meta.file);
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const md = await res.text();
      const { html, toc } = renderMarkdown(md);
      currentHtml = html;
      articleEl.innerHTML = html;

      const tocHtml = toc
        .map((item, idx) => `<a class="toc-link${item.level === 3 ? " is-h3" : ""}${idx === 0 ? " is-active" : ""}" href="#${item.id}">${esc(item.text)}</a>`)
        .join("");
      if (tocEl) tocEl.innerHTML = tocHtml;
      if (mobileTocEl) mobileTocEl.innerHTML = tocHtml;

      window.scrollTo({ top: 0, behavior: "instant" });
      setupTocObserver();
    } catch (err) {
      articleEl.innerHTML = `<h1>${esc(meta.title)}</h1><p>无法直接读取本地 Markdown 文件（${esc(String(err))}）。请通过本地 HTTP 服务或直接打开 <a href="${meta.raw}" target="_blank" rel="noopener">GitHub 原文 ↗</a> 阅读。</p>`;
    }
  }

  document.addEventListener("click", (e) => {
    const tab = e.target.closest("[data-doc]");
    if (tab) {
      loadDoc(tab.dataset.doc, true);
      return;
    }
    const internal = e.target.closest("[data-doc-link]");
    if (internal) {
      e.preventDefault();
      loadDoc(internal.dataset.docLink, true);
      return;
    }
    const copyBtn = e.target.closest(".code-copy");
    if (copyBtn) {
      const code = copyBtn.closest(".code-block")?.querySelector("pre code")?.textContent || "";
      if (navigator.clipboard && code) {
        navigator.clipboard.writeText(code).then(() => {
          copyBtn.textContent = "已复制 ✓";
          showToast("代码已复制到剪贴板");
          setTimeout(() => { copyBtn.textContent = "复制"; }, 1400);
        });
      }
      return;
    }
    if (e.target.closest("#mobile-toc a")) {
      const det = document.getElementById("mobile-toc-details");
      if (det) det.open = false;
    }
  });

  if (searchInput) {
    let debounce = null;
    searchInput.addEventListener("input", () => {
      clearTimeout(debounce);
      debounce = setTimeout(() => applySearchHighlight(searchInput.value), 160);
    });
  }

  window.addEventListener("keydown", (e) => {
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      if (searchInput) {
        searchInput.focus();
        searchInput.select();
      }
    }
  });

  const params = new URLSearchParams(window.location.search);
  const initialDoc = params.get("doc") || (window.location.hash === "#dev" ? "dev" : "user");
  loadDoc(initialDoc, false);
})();
