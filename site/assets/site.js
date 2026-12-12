(() => {
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  /* Header state, reading progress and current section */
  const head = document.getElementById("site-head");
  const toTop = document.querySelector(".to-top");
  const progressBar = document.getElementById("head-progress-bar");
  const navLinks = Array.from(document.querySelectorAll('.head-nav a[href^="#"]'));
  const navSections = navLinks
    .map((link) => document.querySelector(link.getAttribute("href")))
    .filter(Boolean);

  const onScroll = () => {
    const y = window.scrollY;
    if (head) head.classList.toggle("is-scrolled", y > 8);
    if (toTop) toTop.classList.toggle("is-on", y > 640);

    if (progressBar) {
      const max = document.documentElement.scrollHeight - window.innerHeight;
      const ratio = max > 0 ? Math.min(1, Math.max(0, y / max)) : 0;
      progressBar.style.transform = `scaleX(${ratio})`;
    }

    let active = "";
    navSections.forEach((section) => {
      if (section.offsetTop - 140 <= y) active = `#${section.id}`;
    });
    navLinks.forEach((link) => {
      link.classList.toggle("is-active", link.getAttribute("href") === active);
    });
  };
  onScroll();
  window.addEventListener("scroll", onScroll, { passive: true });
  window.addEventListener("resize", onScroll);

  /* Poster data for the lightbox: always the full archive order. */
  const cards = Array.from(document.querySelectorAll("#archive-grid .poster-card"));
  const posters = cards.map((card) => ({
    slug: card.dataset.poster,
    src: card.getAttribute("href"),
    title: card.dataset.title || "",
    line: card.dataset.line || "",
  }));
  const indexBySlug = new Map(cards.map((card, i) => [card.dataset.poster, i]));

  const lightbox = document.getElementById("lightbox");
  const lbImg = document.getElementById("lb-img");
  const lbCount = document.getElementById("lb-count");
  const lbTitle = document.getElementById("lb-title");
  const lbLine = document.getElementById("lb-line");
  const lbCaption = document.querySelector(".lb-caption");
  const lbShare = document.getElementById("lb-share");
  const lbDownload = document.getElementById("lb-download");
  const lbToast = document.getElementById("lb-toast");
  let current = -1;
  let lastFocus = null;
  let closing = false;
  let toastTimer = 0;

  const pad = (n) => String(n).padStart(2, "0");

  const setHash = (value) => {
    try {
      const next = value ? `#${value}` : location.pathname + location.search;
      history.replaceState(null, "", next);
    } catch {
      /* file:// or a locked-down browser: the page still works without a hash */
    }
  };

  const showLbToast = (message) => {
    if (!lbToast) return;
    lbToast.textContent = message;
    lbToast.classList.add("is-on");
    window.clearTimeout(toastTimer);
    toastTimer = window.setTimeout(() => lbToast.classList.remove("is-on"), 2200);
  };

  const copyText = async (text) => {
    try {
      if (navigator.clipboard && window.isSecureContext) {
        await navigator.clipboard.writeText(text);
        return true;
      }
    } catch {
      /* fall through to the legacy path */
    }
    try {
      const field = document.createElement("textarea");
      field.value = text;
      field.setAttribute("readonly", "");
      field.style.position = "fixed";
      field.style.opacity = "0";
      document.body.appendChild(field);
      field.select();
      const ok = document.execCommand("copy");
      field.remove();
      return ok;
    } catch {
      return false;
    }
  };

  const preload = (i) => {
    const item = posters[i];
    if (!item || !item.src) return;
    const img = new Image();
    img.src = item.src;
  };

  const render = (i, { syncHash = true } = {}) => {
    const item = posters[i];
    if (!item) return;
    current = i;
    lbImg.src = item.src;
    lbImg.alt = `PerlumeCut 海报：${item.title}。${item.line}`;
    lbCount.textContent = `${pad(i + 1)} / ${posters.length}`;
    lbTitle.textContent = item.title;
    lbLine.textContent = item.line;
    if (lbDownload) {
      lbDownload.href = item.src;
      lbDownload.setAttribute("download", `PerlumeCut-${item.slug}.webp`);
    }
    if (syncHash) setHash(item.slug);
    preload(i + 1);
    preload(i - 1);
  };

  const closeLightbox = () => {
    if (!lightbox || !lightbox.open || closing) return;
    closing = true;
    lightbox.classList.add("is-closing");
    const finish = () => {
      lightbox.close();
      lightbox.classList.remove("is-closing");
      closing = false;
      document.documentElement.classList.remove("has-dialog");
      setHash("");
    };
    window.setTimeout(finish, reduceMotion.matches ? 0 : 170);
  };

  const openLightbox = (slug, { syncHash = true } = {}) => {
    const index = indexBySlug.get(slug);
    if (index === undefined || !lightbox) return;
    lastFocus = document.activeElement;
    render(index, { syncHash });
    lightbox.showModal();
    document.documentElement.classList.add("has-dialog");
    lightbox.querySelector(".lb-close").focus({ preventScroll: true });
  };

  document.addEventListener("click", (event) => {
    const link = event.target.closest("[data-poster]");
    if (link && lightbox) {
      event.preventDefault();
      openLightbox(link.dataset.poster);
    }
  });

  if (lightbox) {
    if (lbCaption) lbCaption.setAttribute("aria-live", "polite");

    lightbox.querySelector(".lb-close").addEventListener("click", closeLightbox);
    lightbox.querySelector(".lb-prev").addEventListener("click", () => {
      render((current - 1 + posters.length) % posters.length);
    });
    lightbox.querySelector(".lb-next").addEventListener("click", () => {
      render((current + 1) % posters.length);
    });

    lightbox.addEventListener("keydown", (event) => {
      if (event.key === "ArrowLeft") {
        event.preventDefault();
        render((current - 1 + posters.length) % posters.length);
      } else if (event.key === "ArrowRight") {
        event.preventDefault();
        render((current + 1) % posters.length);
      }
    });

    lightbox.addEventListener("cancel", (event) => {
      event.preventDefault();
      closeLightbox();
    });

    lightbox.addEventListener("click", (event) => {
      if (event.target === lightbox) closeLightbox();
    });

    lightbox.addEventListener("close", () => {
      document.documentElement.classList.remove("has-dialog");
      if (lastFocus && typeof lastFocus.focus === "function") {
        lastFocus.focus({ preventScroll: true });
      }
    });

    if (lbShare) {
      lbShare.addEventListener("click", async () => {
        const item = posters[current];
        if (!item) return;
        const shareUrl = new URL(location.href);
        shareUrl.hash = item.slug;
        const data = {
          title: `PerlumeCut — ${item.title}`,
          text: `${item.title}：${item.line}`,
          url: shareUrl.href,
        };
        if (navigator.share) {
          showLbToast("正在打开分享");
          try {
            await navigator.share(data);
            showLbToast("已分享");
            return;
          } catch (error) {
            if (error && error.name === "AbortError") return;
          }
        }
        const ok = await copyText(shareUrl.href);
        showLbToast(ok ? "链接已复制" : "复制失败，请从地址栏复制");
      });
    }

    if (lbDownload) {
      lbDownload.addEventListener("click", () => showLbToast("开始下载海报"));
    }

    const initial = decodeURIComponent(location.hash.slice(1));
    if (initial && indexBySlug.has(initial)) {
      window.setTimeout(() => openLightbox(initial, { syncHash: false }), 120);
    }

    window.addEventListener("hashchange", () => {
      const slug = decodeURIComponent(location.hash.slice(1));
      if (slug && indexBySlug.has(slug)) {
        if (lightbox.open) {
          if (!posters[current] || posters[current].slug !== slug) {
            render(indexBySlug.get(slug), { syncHash: false });
          }
        } else {
          openLightbox(slug, { syncHash: false });
        }
      } else if (!slug && lightbox.open) {
        closeLightbox();
      }
    });
  }

  /* Archive: category filter, search, result count and random poster */
  const chips = Array.from(document.querySelectorAll(".chip[data-filter]"));
  const grid = document.getElementById("archive-grid");
  const searchInput = document.getElementById("poster-search");
  const countEl = document.getElementById("archive-count");
  const emptyEl = document.getElementById("archive-empty");
  const randomBtn = document.getElementById("random-poster");
  const clearBtn = document.getElementById("clear-search");
  let activeFilter = "all";
  let query = "";

  const aliases = {
    "poster-01": "首页 最近工程 继续 项目",
    "poster-02": "编辑器 时间线 多轨 剪辑 轨道",
    "poster-03": "检查器 片段 变换 属性",
    "poster-04": "调色 色轮 曲线 电影色 一级 二级",
    "poster-05": "字幕 文字 标题 srt 语音识别",
    "poster-06": "遮罩 蒙版 形状",
    "poster-07": "滤镜 预设 风格",
    "poster-08": "抠像 绿幕 背景 移除",
    "poster-09": "转场 溶解 缩放",
    "poster-10": "动画 关键帧 入场 出场",
    "poster-11": "导出 4k 1080p h.264 hevc 码率",
    "poster-12": "60帧 帧率 流畅",
    "poster-13": "设置 通用 语言 代理",
    "poster-14": "外观 深色 浅色 主题 主色 accent",
    "poster-15": "版本 更新 1.0.0",
    "poster-aurora": "aurora 极光 紫蓝 风格",
    "poster-graffiti": "graffiti 涂鸦 米色 荧光 风格",
    "poster-graffiti-b": "graffiti 涂鸦 荧光 大字 风格",
    "poster-paper": "paper 纸张 米白 风格",
    "poster-summer": "summer 夏天 海风 盐 风格",
  };

  const normalize = (value) => (value || "").toLowerCase().replace(/\s+/g, "");
  const searchIndex = new Map(
    cards.map((card) => [
      card,
      normalize(
        [
          card.dataset.title,
          card.dataset.line,
          card.dataset.poster,
          aliases[card.dataset.poster] || "",
        ].join(" ")
      ),
    ])
  );

  const setFilter = (value) => {
    activeFilter = value;
    chips.forEach((chip) => {
      chip.setAttribute("aria-pressed", String(chip.dataset.filter === value));
    });
  };

  const applyFilters = () => {
    if (!grid) return;
    const q = normalize(query);
    let shown = 0;
    cards.forEach((card) => {
      const matchesCategory = activeFilter === "all" || card.dataset.cat === activeFilter;
      const matchesQuery = !q || (searchIndex.get(card) || "").includes(q);
      const visible = matchesCategory && matchesQuery;
      card.hidden = !visible;
      if (visible) shown += 1;
    });
    if (countEl) countEl.textContent = `显示 ${shown} / ${posters.length} 张`;
    if (emptyEl) emptyEl.hidden = shown !== 0;
    if (randomBtn) randomBtn.disabled = shown === 0;
  };

  chips.forEach((chip) => {
    chip.addEventListener("click", () => {
      setFilter(chip.dataset.filter);
      applyFilters();
    });
  });

  if (searchInput) {
    searchInput.addEventListener("input", () => {
      query = searchInput.value;
      applyFilters();
    });
    searchInput.addEventListener("keydown", (event) => {
      if (event.key !== "Escape") return;
      if (searchInput.value) {
        event.preventDefault();
        searchInput.value = "";
        query = "";
        applyFilters();
      } else {
        searchInput.blur();
      }
    });
  }

  if (clearBtn) {
    clearBtn.addEventListener("click", () => {
      query = "";
      if (searchInput) searchInput.value = "";
      setFilter("all");
      applyFilters();
      searchInput?.focus();
    });
  }

  if (randomBtn) {
    randomBtn.addEventListener("click", () => {
      const pool = cards.filter((card) => !card.hidden);
      if (!pool.length) return;
      const card = pool[Math.floor(Math.random() * pool.length)];
      openLightbox(card.dataset.poster);
    });
  }

  document.addEventListener("keydown", (event) => {
    if (event.key !== "/" || event.metaKey || event.ctrlKey || event.altKey) return;
    if (lightbox?.open) return;
    const target = event.target;
    if (
      target &&
      (target.matches("input, textarea, select") || target.isContentEditable)
    ) {
      return;
    }
    if (searchInput) {
      event.preventDefault();
      searchInput.focus();
    }
  });

  applyFilters();

  /* Rail: arrows, progress, mouse drag */
  const rail = document.getElementById("rail-track");
  const progress = document.getElementById("rail-progress-bar");
  if (rail && progress) {
    const step = () => {
      const card = rail.querySelector(".rail-card");
      if (!card) return 320;
      const styles = window.getComputedStyle(rail);
      const gap = parseFloat(styles.columnGap || styles.gap || "16") || 16;
      return card.getBoundingClientRect().width + gap;
    };

    const updateProgress = () => {
      const max = rail.scrollWidth - rail.clientWidth;
      const ratio = max > 0 ? rail.scrollLeft / max : 0;
      progress.style.transform = `scaleX(${0.18 + ratio * 0.82})`;
    };
    updateProgress();
    rail.addEventListener("scroll", updateProgress, { passive: true });
    window.addEventListener("resize", updateProgress);

    document.querySelectorAll("[data-rail-dir]").forEach((button) => {
      button.addEventListener("click", () => {
        const dir = Number(button.dataset.railDir) || 1;
        rail.scrollBy({
          left: dir * step(),
          behavior: reduceMotion.matches ? "auto" : "smooth",
        });
      });
    });

    let down = false;
    let dragged = false;
    let startX = 0;
    let startLeft = 0;
    let suppressClick = false;

    rail.addEventListener("pointerdown", (event) => {
      if (event.pointerType !== "mouse" || event.button !== 0) return;
      down = true;
      dragged = false;
      startX = event.clientX;
      startLeft = rail.scrollLeft;
    });

    rail.addEventListener("pointermove", (event) => {
      if (!down) return;
      const dx = event.clientX - startX;
      if (!dragged && Math.abs(dx) > 5) {
        dragged = true;
        rail.classList.add("is-dragging");
        rail.setPointerCapture(event.pointerId);
      }
      if (dragged) {
        event.preventDefault();
        rail.scrollLeft = startLeft - dx;
      }
    });

    const endDrag = (event) => {
      if (!down) return;
      down = false;
      if (dragged) {
        suppressClick = true;
        window.setTimeout(() => {
          suppressClick = false;
        }, 0);
        rail.classList.remove("is-dragging");
        if (rail.hasPointerCapture(event.pointerId)) {
          rail.releasePointerCapture(event.pointerId);
        }
      }
    };
    rail.addEventListener("pointerup", endDrag);
    rail.addEventListener("pointercancel", endDrag);
    rail.addEventListener(
      "click",
      (event) => {
        if (suppressClick) {
          event.preventDefault();
          event.stopPropagation();
        }
      },
      true
    );
  }
})();
