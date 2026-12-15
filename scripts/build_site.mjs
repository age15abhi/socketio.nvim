import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const ROOT = path.resolve(__dirname, "..");
const DOC_DIR = path.join(ROOT, "doc");
const MEDIA_DIR = path.join(DOC_DIR, "media");
const SITE_ASSETS = path.join(ROOT, "site");
const OUT_DIR = path.join(ROOT, "_site");

const STEPS = [
  {
    id: "overview",
    stepNum: "0",
    navLabel: "Overview & Video Demo",
    mdFile: "README.md",
    outFile: "index.html",
    shortDesc: "Project summary, live video walkthrough, and OS agent setup prompts.",
  },
  {
    id: "installation",
    stepNum: "1",
    navLabel: "Installation & Health",
    mdFile: "installation.md",
    outFile: "installation.html",
    shortDesc: "Requirements, lazy.nvim, vim-plug, pack install, and :checkhealth.",
  },
  {
    id: "quick-start",
    stepNum: "2",
    navLabel: "Quick Start (60s)",
    mdFile: "quick-start.md",
    outFile: "quick-start.html",
    shortDesc: "Run your first .sio block or connect straight from the dashboard.",
  },
  {
    id: "sio-files",
    stepNum: "3",
    navLabel: "Request Files (.sio)",
    mdFile: "sio-files.md",
    outFile: "sio-files.html",
    shortDesc: "Dividers, variables, dynamic tokens, headers, payloads, and keymaps.",
  },
  {
    id: "ui-and-commands",
    stepNum: "4",
    navLabel: "UI & 19 Commands",
    mdFile: "ui-and-commands.md",
    outFile: "ui-and-commands.html",
    shortDesc: "Floating panes, log filtering, history replay, and Ex commands.",
  },
  {
    id: "profiles-and-api",
    stepNum: "5",
    navLabel: "Profiles, Settings & API",
    mdFile: "profiles-and-api.md",
    outFile: "profiles-and-api.html",
    shortDesc: "setup() options, .socketio.json profiles, statusline(), and Lua API.",
  },
];

function escapeHtml(str) {
  return str
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function slugify(text) {
  return text
    .toLowerCase()
    .replace(/`([^`]+)`/g, "$1")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

function resolveDocHref(href) {
  if (/^https?:\/\//i.test(href) || href.startsWith("#")) return href;
  if (href === "../README.md" || href === "README.md") {
    return "https://github.com/age15abhi/socketio.nvim#readme";
  }
  if (href === "socketio.txt") {
    return "https://github.com/age15abhi/socketio.nvim/blob/main/doc/socketio.txt";
  }
  const clean = href.replace(/^\.\//, "");
  const matched = STEPS.find((s) => s.mdFile === clean);
  if (matched) return matched.outFile;
  return clean;
}

function renderInline(raw) {
  // Stash inline code spans first so HTML chars & links inside backticks stay untouched
  const codes = [];
  let text = raw.replace(/`([^`]+)`/g, (_, inner) => {
    const idx = codes.length;
    codes.push(`<code>${escapeHtml(inner)}</code>`);
    return `\x00CODE_${idx}\x00`;
  });

  // Escape remaining plain text
  text = escapeHtml(text);

  // Markdown images (fallback inline image)
  text = text.replace(/!\[([^\]]*)\]\(([^)]+)\)/g, (_, alt, src) => {
    return `<img src="${escapeHtml(resolveDocHref(src))}" alt="${alt}">`;
  });

  // Markdown links
  text = text.replace(/\[([^\]]+)\]\(([^)]+)\)/g, (_, label, href) => {
    const target = resolveDocHref(href);
    const ext = /^https?:\/\//i.test(target) ? ' target="_blank" rel="noopener noreferrer"' : "";
    return `<a href="${escapeHtml(target)}"${ext}>${label}</a>`;
  });

  // Bold
  text = text.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");

  // Restore inline code spans
  text = text.replace(/\x00CODE_(\d+)\x00/g, (_, idx) => codes[Number(idx)]);
  return text;
}

function splitTableRow(line) {
  const safe = line.replace(/\\\|/g, "\x00PIPE\x00").trim();
  const trimmed = safe.replace(/^\|/, "").replace(/\|$/, "");
  return trimmed.split("|").map((c) => c.trim().replace(/\x00PIPE\x00/g, "|"));
}

let codeCounter = 0;

function renderMarkdown(mdText, options = {}) {
  const lines = mdText.replace(/\r\n/g, "\n").split("\n");
  const headings = [];
  const sectionsForSearch = [];
  let currentHeadingText = options.pageTitle || "Overview";
  let currentTextBuf = [];

  const html = [];
  let i = 0;
  let pageTitle = options.pageTitle || "";

  function flushSearchSection() {
    const joined = currentTextBuf.join(" ").replace(/\s+/g, " ").trim();
    if (joined) {
      sectionsForSearch.push({
        title: currentHeadingText,
        url: options.outFile + (currentHeadingText === pageTitle ? "" : `#${slugify(currentHeadingText)}`),
        page: options.navLabel,
        text: joined.slice(0, 220),
      });
    }
    currentTextBuf = [];
  }

  while (i < lines.length) {
    const line = lines[i];
    const trimmed = line.trim();

    if (!trimmed) {
      i++;
      continue;
    }

    // Fenced code block
    if (trimmed.startsWith("```")) {
      const lang = trimmed.slice(3).trim() || "text";
      const codeLines = [];
      i++;
      while (i < lines.length && !lines[i].trim().startsWith("```")) {
        codeLines.push(lines[i]);
        i++;
      }
      i++; // consume closing fence
      codeCounter++;
      const cid = `code-block-${codeCounter}`;
      html.push(
        `<div class="code-block">` +
          `<div class="code-head"><span>${escapeHtml(lang)}</span>` +
          `<button class="copy-btn" type="button" data-copy-target="${cid}">Copy</button></div>` +
          `<pre><code id="${cid}">${escapeHtml(codeLines.join("\n"))}</code></pre></div>`
      );
      continue;
    }

    // Headings
    const hMatch = /^(#{1,3})\s+(.+)$/.exec(trimmed);
    if (hMatch) {
      const level = hMatch[1].length;
      const rawTitle = hMatch[2].trim();
      if (level === 1 && !pageTitle) {
        pageTitle = rawTitle.replace(/`/g, "");
      }
      if (level === 1 && options.skipH1) {
        i++;
        continue;
      }
      flushSearchSection();
      const id = slugify(rawTitle);
      currentHeadingText = rawTitle.replace(/`/g, "");
      if (level === 2 || level === 3) {
        headings.push({ level, id, text: currentHeadingText });
      }
      html.push(`<h${level} id="${id}">${renderInline(rawTitle)}</h${level}>`);
      i++;
      continue;
    }

    // Standalone image figure ![alt](src)
    const imgMatch = /^!\[([^\]]*)\]\(([^)]+)\)$/.exec(trimmed);
    if (imgMatch) {
      const alt = imgMatch[1];
      const src = resolveDocHref(imgMatch[2]);
      html.push(
        `<figure class="media-figure">` +
          `<img src="${escapeHtml(src)}" alt="${escapeHtml(alt)}" onclick="openLightbox(this)">` +
          (alt ? `<figcaption>${escapeHtml(alt)}</figcaption>` : "") +
        `</figure>`
      );
      i++;
      continue;
    }

    // Markdown table
    if (trimmed.startsWith("|") && i + 1 < lines.length && /^\|\s*[-:]+/.test(lines[i + 1].trim())) {
      const headers = splitTableRow(trimmed);
      i += 2; // skip header + separator
      const rows = [];
      while (i < lines.length && lines[i].trim().startsWith("|")) {
        rows.push(splitTableRow(lines[i].trim()));
        i++;
      }
      const ths = headers.map((h) => `<th>${renderInline(h)}</th>`).join("");
      const trs = rows
        .map((r) => `<tr>${r.map((c) => `<td>${renderInline(c)}</td>`).join("")}</tr>`)
        .join("");
      html.push(`<div class="table-wrap"><table><thead><tr>${ths}</tr></thead><tbody>${trs}</tbody></table></div>`);
      currentTextBuf.push(headers.join(" "), ...rows.flat().map((c) => c.replace(/`/g, "")));
      continue;
    }

    // Ordered list
    const olMatch = /^(\d+)\.\s+(.+)$/.exec(trimmed);
    if (olMatch) {
      const startNum = Number(olMatch[1]);
      const items = [];
      while (i < lines.length) {
        const m = /^(\d+)\.\s+(.+)$/.exec(lines[i].trim());
        if (!m) break;
        items.push(m[2]);
        currentTextBuf.push(m[2].replace(/`/g, ""));
        i++;
      }
      const startAttr = startNum > 1 ? ` start="${startNum}"` : "";
      html.push(`<ol${startAttr}>${items.map((it) => `<li>${renderInline(it)}</li>`).join("")}</ol>`);
      continue;
    }

    // Unordered list
    if (/^-\s+/.test(trimmed)) {
      const items = [];
      while (i < lines.length && /^-\s+/.test(lines[i].trim())) {
        const item = lines[i].trim().replace(/^-\s+/, "");
        items.push(item);
        currentTextBuf.push(item.replace(/`/g, ""));
        i++;
      }
      html.push(`<ul>${items.map((it) => `<li>${renderInline(it)}</li>`).join("")}</ul>`);
      continue;
    }

    // Paragraph (stop before structural blocks)
    const paraLines = [];
    while (i < lines.length) {
      const cur = lines[i].trim();
      if (
        !cur ||
        cur.startsWith("```") ||
        /^#{1,3}\s+/.test(cur) ||
        /^!\[([^\]]*)\]\(([^)]+)\)$/.test(cur) ||
        cur.startsWith("|") ||
        /^(\d+)\.\s+/.test(cur) ||
        /^-\s+/.test(cur)
      ) {
        break;
      }
      paraLines.push(cur);
      i++;
    }
    const para = paraLines.join(" ");
    currentTextBuf.push(para.replace(/`/g, ""));
    if (para.startsWith("Note:")) {
      const body = para.slice(5).trim();
      html.push(`<div class="callout-note"><strong>Note:</strong> ${renderInline(body)}</div>`);
    } else {
      html.push(`<p>${renderInline(para)}</p>`);
    }
  }
  flushSearchSection();
  return { html: html.join("\n"), headings, pageTitle, sectionsForSearch };
}

function extractAgentPrompts(readmeText) {
  function grab(heading) {
    const esc = heading.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const re = new RegExp(`###\\s+${esc}\\s+\\\`\\\`\\\`text\\n([\\s\\S]*?)\\n\\\`\\\`\\\``, "m");
    const m = re.exec(readmeText.replace(/\r\n/g, "\n"));
    return m ? m[1].trim() : "";
  }
  return {
    windows: grab("Windows Prompt"),
    linux: grab("Linux Prompt"),
    macos: grab("macOS Prompt"),
  };
}

function buildPageShell({ step, stepIdx, bodyHtml, headings, searchIndexJson }) {
  const prev = stepIdx > 0 ? STEPS[stepIdx - 1] : null;
  const next = stepIdx < STEPS.length - 1 ? STEPS[stepIdx + 1] : null;
  const pct = Math.round(((stepIdx + 1) / STEPS.length) * 100);

  const navHtml = STEPS.map((s) => {
    const active = s.id === step.id ? " active" : "";
    return (
      `<a class="step-link${active}" href="${s.outFile}">` +
      `<span class="step-num">${s.stepNum}</span>` +
      `<span>${escapeHtml(s.navLabel)}</span></a>`
    );
  }).join("\n");

  const tocHtml = headings.length
    ? headings
        .map(
          (h) =>
            `<a class="toc-link h${h.level}" href="#${escapeHtml(h.id)}">${escapeHtml(h.text)}</a>`
        )
        .join("\n")
    : `<span class="toc-link">Step ${step.stepNum} of ${STEPS.length - 1}</span>`;

  const pagerHtml =
    `<nav class="pager" aria-label="Step navigation">` +
    (prev
      ? `<a class="pager-card prev" href="${prev.outFile}"><span class="pager-dir">&larr; Previous Step</span><span class="pager-label">${escapeHtml(prev.navLabel)}</span></a>`
      : `<div></div>`) +
    (next
      ? `<a class="pager-card next" href="${next.outFile}"><span class="pager-dir">Next Step &rarr;</span><span class="pager-label">${escapeHtml(next.navLabel)}</span></a>`
      : `<a class="pager-card next" href="index.html"><span class="pager-dir">Back to Start &rarr;</span><span class="pager-label">Overview &amp; Video Demo</span></a>`) +
    `</nav>`;

  return `<!DOCTYPE html>
<html lang="en" data-theme="light">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${escapeHtml(step.navLabel)} — socketio.nvim Docs</title>
  <meta name="description" content="${escapeHtml(step.shortDesc)}">
  <link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'%3E%3Crect width='64' height='64' rx='16' fill='%231a73e8'/%3E%3Ctext x='50%25' y='54%25' dominant-baseline='middle' text-anchor='middle' font-family='sans-serif' font-weight='bold' font-size='34' fill='%23ffffff'%3ES%3C/text%3E%3C/svg%3E">
  <link rel="stylesheet" href="styles.css">
</head>
<body>
  <header class="topbar">
    <div style="display:flex;align-items:center;gap:10px;">
      <button id="menu-toggle" class="icon-btn menu-btn" type="button">Steps</button>
      <a class="brand" href="index.html">
        <span>socketio.nvim</span>
        <span class="brand-badge">Neovim Plugin</span>
      </a>
    </div>
    <div class="topbar-right">
      <div class="search-box">
        <input id="doc-search" class="search-input" type="search" placeholder="Search documentation..." autocomplete="off">
        <div id="search-results" class="search-results"></div>
      </div>
      <button id="theme-toggle" class="icon-btn" type="button">Dark theme</button>
      <a class="icon-btn" href="https://github.com/age15abhi/socketio.nvim" target="_blank" rel="noopener noreferrer">GitHub</a>
    </div>
  </header>

  <div class="shell">
    <aside id="sidebar" class="sidebar">
      <div class="nav-section-title">Step-by-Step Guide</div>
      <nav class="step-nav">${navHtml}</nav>
      <div class="sidebar-footer">
        <strong>In Neovim:</strong><br>
        Use <code>:help socketio</code> for built-in Vim help or press <code>?</code> inside the UI.
      </div>
    </aside>

    <main class="main">
      <div class="step-progress">
        <span>${stepIdx === 0 ? "Overview &amp; Walkthrough" : `Step ${step.stepNum} of ${STEPS.length - 1}: ${escapeHtml(step.navLabel)}`}</span>
        <div class="progress-track" aria-hidden="true"><div class="progress-fill" style="width:${pct}%"></div></div>
      </div>
      <article class="doc-body">
        ${bodyHtml}
      </article>
      ${pagerHtml}
    </main>

    <aside class="toc">
      <div class="nav-section-title">On This Page</div>
      <div class="toc-list">${tocHtml}</div>
    </aside>
  </div>

  <div id="lightbox" class="lightbox" role="dialog" aria-label="Zoomed image preview">
    <img id="lightbox-img" alt="">
  </div>

  <script>window.SIO_SEARCH_INDEX = ${searchIndexJson};</script>
  <script src="app.js"></script>
</body>
</html>`;
}

function buildOverviewExtras(agentPrompts) {
  const hero = `
  <section class="hero">
    <div class="hero-kicker">Neovim 0.10+ &middot; Node.js 18+ &middot; Zero per-project setup</div>
    <h1>socketio.nvim</h1>
    <p class="hero-desc">
      A universal Socket.IO client for Neovim. Send Socket.IO events from a single <code>.sio</code> request file with <code>Enter</code> (<code>&lt;CR&gt;</code>), or explore live traffic, acknowledgements, and saved profiles in an adaptive dashboard.
    </p>
    <div class="hero-actions">
      <a class="btn-primary" href="installation.html">Start Step 1: Installation &rarr;</a>
      <a class="btn-secondary" href="quick-start.html">Open Quick Start</a>
      <a class="btn-secondary" href="https://github.com/age15abhi/socketio.nvim" target="_blank" rel="noopener noreferrer">View on GitHub</a>
    </div>
  </section>

  <section class="feature-grid">
    <div class="feature-card">
      <h3>Single-File .sio Workflow</h3>
      <p>Type <code>:SocketIONew</code> in a project folder, put the cursor on an <code>EMIT</code> or <code>ACK</code> block, and press <code>Enter</code> (<code>&lt;CR&gt;</code>) to connect on its own and read responses in a live side split.</p>
    </div>
    <div class="feature-card">
      <h3>Interactive Multi-Pane UI</h3>
      <p>Edit JSON payloads with validation, switch <code>[ACK]</code> mode, filter logs by event name, copy payloads, and send history items again without exit from Neovim.</p>
    </div>
    <div class="feature-card">
      <h3>Profiles, Tokens &amp; Lua API</h3>
      <p>Share team targets with <code>.socketio.json</code>, expand <code>\${ENV_VAR}</code> secrets, add statusline feedback, or call Lua functions directly.</p>
    </div>
  </section>

  <section class="media-card">
    <div class="media-card-bar">
      <span>Live Walkthrough Video (<code>demo.webm</code>)</span>
      <a href="media/demo.gif" target="_blank">Open Animated GIF</a>
    </div>
    <video controls autoplay loop muted playsinline poster="media/step3-interactive-ui.png">
      <source src="media/demo.webm" type="video/webm">
      <img src="media/demo.gif" alt="socketio.nvim demo animation">
    </video>
  </section>

  <section>
    <h2>Zero-Effort AI Agent Setup</h2>
    <p>Select your platform below and paste the prompt into your AI coding agent to install and verify <code>socketio.nvim</code> automatically.</p>
    <div class="tabs-wrap">
      <div class="tabs-header">
        <div class="tab-buttons">
          <button class="tab-btn active" type="button" data-tab="win">Windows</button>
          <button class="tab-btn" type="button" data-tab="linux">Linux</button>
          <button class="tab-btn" type="button" data-tab="mac">macOS</button>
        </div>
        <button id="copy-active-prompt" class="copy-btn" type="button">Copy Prompt</button>
      </div>
      <div id="tab-win" class="tab-panel active"><pre>${escapeHtml(agentPrompts.windows)}</pre></div>
      <div id="tab-linux" class="tab-panel"><pre>${escapeHtml(agentPrompts.linux)}</pre></div>
      <div id="tab-mac" class="tab-panel"><pre>${escapeHtml(agentPrompts.macos)}</pre></div>
    </div>
  </section>

  <section>
    <h2>Step-by-Step Documentation Path</h2>
    <div class="roadmap-grid">
      ${STEPS.slice(1)
        .map(
          (s) =>
            `<a class="roadmap-card" href="${s.outFile}">` +
            `<span class="roadmap-step">Step ${s.stepNum}</span>` +
            `<span class="roadmap-title">${escapeHtml(s.navLabel)}</span>` +
            `<span class="roadmap-sub">${escapeHtml(s.shortDesc)}</span></a>`
        )
        .join("")}
    </div>
  </section>
  `;
  return hero;
}

function build() {
  if (fs.existsSync(OUT_DIR)) {
    fs.rmSync(OUT_DIR, { recursive: true, force: true });
  }
  fs.mkdirSync(OUT_DIR, { recursive: true });
  fs.cpSync(MEDIA_DIR, path.join(OUT_DIR, "media"), { recursive: true });
  fs.copyFileSync(path.join(SITE_ASSETS, "styles.css"), path.join(OUT_DIR, "styles.css"));
  fs.copyFileSync(path.join(SITE_ASSETS, "app.js"), path.join(OUT_DIR, "app.js"));
  // Disable Jekyll processing on GitHub Pages cleanly
  fs.writeFileSync(path.join(OUT_DIR, ".nojekyll"), "", "utf8");

  const rootReadme = fs.readFileSync(path.join(ROOT, "README.md"), "utf8");
  const agentPrompts = extractAgentPrompts(rootReadme);

  const parsedPages = [];
  const allSearchEntries = [];

  for (const step of STEPS) {
    const raw = fs.readFileSync(path.join(DOC_DIR, step.mdFile), "utf8");
    const isOverview = step.id === "overview";
    const parsed = renderMarkdown(raw, {
      pageTitle: step.navLabel,
      outFile: step.outFile,
      navLabel: step.navLabel,
      skipH1: isOverview,
    });

    let bodyHtml = parsed.html;
    if (isOverview) {
      // Drop duplicate standalone gif image from doc/README.md since hero embeds interactive <video> player
      bodyHtml = bodyHtml.replace(/<figure class="media-figure">[\s\S]*?demo\.gif[\s\S]*?<\/figure>/, "");
      bodyHtml = buildOverviewExtras(agentPrompts) + bodyHtml;
    } else if (step.id === "sio-files") {
      bodyHtml +=
        `<h2 id="visual-preview">Visual Preview</h2>` +
        `<figure class="media-figure">` +
        `<img src="media/step1-sio-run.png" alt="Running an EMIT echo block inside a .sio file" onclick="openLightbox(this)">` +
        `<figcaption>Press Enter (&lt;CR&gt;) on a block to connect and open the live response split.</figcaption>` +
        `</figure>` +
        `<figure class="media-figure">` +
        `<img src="media/step2-sio-ack.png" alt="Running an ACK ping block showing latency in milliseconds" onclick="openLightbox(this)">` +
        `<figcaption>ACK blocks and Ctrl+a (&lt;C-a&gt;) display round-trip latency and incoming server push payloads.</figcaption>` +
        `</figure>`;
    }

    parsedPages.push({ step, bodyHtml, headings: parsed.headings });
    allSearchEntries.push(...parsed.sectionsForSearch);
  }

  const searchIndexJson = JSON.stringify(allSearchEntries).replace(/<\/script/gi, "<\\/script");

  for (let i = 0; i < parsedPages.length; i++) {
    const { step, bodyHtml, headings } = parsedPages[i];
    const fullHtml = buildPageShell({
      step,
      stepIdx: i,
      bodyHtml,
      headings,
      searchIndexJson,
    });
    fs.writeFileSync(path.join(OUT_DIR, step.outFile), fullHtml, "utf8");
  }

  console.log(`Built ${parsedPages.length} static pages into ${OUT_DIR}`);
  for (const f of fs.readdirSync(OUT_DIR)) {
    console.log(`  _site/${f}`);
  }
}

build();
