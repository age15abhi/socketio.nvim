(function () {
  var root = document.documentElement;
  var savedTheme = localStorage.getItem("sio_docs_theme_m3");
  if (savedTheme === "light" || savedTheme === "dark") {
    root.setAttribute("data-theme", savedTheme);
  }

  var themeBtn = document.getElementById("theme-toggle");
  if (themeBtn) {
    function syncLabel() {
      var isDark = root.getAttribute("data-theme") === "dark";
      themeBtn.textContent = isDark ? "Light theme" : "Dark theme";
    }
    syncLabel();
    themeBtn.addEventListener("click", function () {
      var next = root.getAttribute("data-theme") === "dark" ? "light" : "dark";
      root.setAttribute("data-theme", next);
      localStorage.setItem("sio_docs_theme_m3", next);
      syncLabel();
    });
  }

  // Mobile sidebar drawer
  var menuBtn = document.getElementById("menu-toggle");
  var sidebar = document.getElementById("sidebar");
  if (menuBtn && sidebar) {
    menuBtn.addEventListener("click", function () {
      sidebar.classList.toggle("open");
    });
  }

  // Copy buttons for code blocks and agent tabs
  document.querySelectorAll("[data-copy-target]").forEach(function (btn) {
    btn.addEventListener("click", function () {
      var sel = btn.getAttribute("data-copy-target");
      var el = sel ? document.getElementById(sel) : null;
      var text = el ? el.textContent : "";
      if (!text) return;
      navigator.clipboard.writeText(text).then(function () {
        var old = btn.textContent;
        btn.textContent = "Copied";
        setTimeout(function () { btn.textContent = old; }, 1400);
      });
    });
  });

  // OS Prompt tabs on Overview page
  var tabButtons = document.querySelectorAll(".tab-btn");
  var tabPanels = document.querySelectorAll(".tab-panel");
  tabButtons.forEach(function (btn) {
    btn.addEventListener("click", function () {
      var target = btn.getAttribute("data-tab");
      tabButtons.forEach(function (b) { b.classList.toggle("active", b === btn); });
      tabPanels.forEach(function (p) { p.classList.toggle("active", p.id === "tab-" + target); });
    });
  });

  // Copy button for active OS prompt tab
  var copyPromptBtn = document.getElementById("copy-active-prompt");
  if (copyPromptBtn) {
    copyPromptBtn.addEventListener("click", function () {
      var active = document.querySelector(".tab-panel.active pre");
      if (!active) return;
      navigator.clipboard.writeText(active.textContent).then(function () {
        copyPromptBtn.textContent = "Copied";
        setTimeout(function () { copyPromptBtn.textContent = "Copy Prompt"; }, 1400);
      });
    });
  }

  // Image lightbox
  var lightbox = document.getElementById("lightbox");
  var lightboxImg = document.getElementById("lightbox-img");
  window.openLightbox = function (imgEl) {
    if (!lightbox || !lightboxImg) return;
    lightboxImg.src = imgEl.src;
    lightboxImg.alt = imgEl.alt || "";
    lightbox.classList.add("open");
  };
  if (lightbox) {
    lightbox.addEventListener("click", function () {
      lightbox.classList.remove("open");
    });
  }

  // Quick search across pages
  var searchInput = document.getElementById("doc-search");
  var searchResults = document.getElementById("search-results");
  var idx = window.SIO_SEARCH_INDEX || [];
  if (searchInput && searchResults) {
    searchInput.addEventListener("input", function () {
      var q = searchInput.value.trim().toLowerCase();
      if (!q) {
        searchResults.classList.remove("open");
        searchResults.innerHTML = "";
        return;
      }
      var matches = idx.filter(function (entry) {
        return entry.title.toLowerCase().indexOf(q) !== -1 ||
          entry.text.toLowerCase().indexOf(q) !== -1;
      }).slice(0, 8);
      if (matches.length === 0) {
        searchResults.innerHTML = '<div class="search-item"><div class="search-item-sub">No matching sections</div></div>';
      } else {
        searchResults.innerHTML = matches.map(function (m) {
          return '<a class="search-item" href="' + m.url + '">' +
            '<div class="search-item-title">' + m.title + '</div>' +
            '<div class="search-item-sub">' + m.page + '</div></a>';
        }).join("");
      }
      searchResults.classList.add("open");
    });

    document.addEventListener("click", function (e) {
      if (!searchResults.contains(e.target) && e.target !== searchInput) {
        searchResults.classList.remove("open");
      }
    });
  }
})();
