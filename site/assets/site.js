(() => {
  const reduceMotion = window.matchMedia("(prefers-reduced-motion: reduce)");

  /* Header state + back-to-top */
  const head = document.getElementById("site-head");
  const toTop = document.querySelector(".to-top");
  const onScroll = () => {
    const y = window.scrollY;
    if (head) head.classList.toggle("is-scrolled", y > 8);
    if (toTop) toTop.classList.toggle("is-on", y > 640);
  };
  onScroll();
  window.addEventListener("scroll", onScroll, { passive: true });

  /* Poster data for the lightbox: always the full archive order. */
  const cards = Array.from(document.querySelectorAll("#archive-grid .poster-card"));
  const posters = cards.map((card) => ({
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
  let current = -1;
  let lastFocus = null;
  let closing = false;

  const pad = (n) => String(n).padStart(2, "0");

  const preload = (i) => {
    const item = posters[i];
    if (!item || !item.src) return;
    const img = new Image();
    img.src = item.src;
  };

  const render = (i) => {
    const item = posters[i];
    if (!item) return;
    current = i;
    lbImg.src = item.src;
    lbImg.alt = `PerlumeCut 海报：${item.title}。${item.line}`;
    lbCount.textContent = `${pad(i + 1)} / ${posters.length}`;
    lbTitle.textContent = item.title;
    lbLine.textContent = item.line;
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
    };
    window.setTimeout(finish, reduceMotion.matches ? 0 : 170);
  };

  const openLightbox = (slug) => {
    const index = indexBySlug.get(slug);
    if (index === undefined || !lightbox) return;
    lastFocus = document.activeElement;
    render(index);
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
  }

  /* Filter chips */
  const chips = Array.from(document.querySelectorAll(".chip[data-filter]"));
  const grid = document.getElementById("archive-grid");
  chips.forEach((chip) => {
    chip.addEventListener("click", () => {
      const filter = chip.dataset.filter;
      chips.forEach((c) => c.setAttribute("aria-pressed", String(c === chip)));
      if (!grid) return;
      Array.from(grid.children).forEach((card) => {
        card.hidden = filter !== "all" && card.dataset.cat !== filter;
      });
    });
  });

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
