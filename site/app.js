(() => {
  "use strict";
  const tabs = [...document.querySelectorAll('[role="tab"]')];
  const viewOf = (tab) => document.getElementById(tab.getAttribute("aria-controls"));

  function select(tab) {
    for (const other of tabs) {
      const selected = other === tab;
      other.setAttribute("aria-selected", selected);
      other.tabIndex = selected ? 0 : -1;
      viewOf(other).classList.toggle("on", selected);
    }
  }

  tabs.forEach((tab, index) => {
    tab.addEventListener("click", () => select(tab));
    tab.addEventListener("keydown", (event) => {
      const next = {
        ArrowRight: (index + 1) % tabs.length,
        ArrowLeft: (index - 1 + tabs.length) % tabs.length,
        Home: 0,
        End: tabs.length - 1,
      }[event.key];
      if (next === undefined) return;
      event.preventDefault();
      select(tabs[next]);
      tabs[next].focus();
    });
  });

  // The other screenshots wait for someone to reach for the tabs, then load together.
  const loadAll = () => tabs.forEach((tab) => { viewOf(tab).querySelector("img").loading = "eager"; });
  const list = document.querySelector('[role="tablist"]');
  for (const type of ["pointerenter", "touchstart", "focusin"]) {
    list?.addEventListener(type, loadAll, { once: true, passive: true });
  }

  // Download opens the install page, which starts the newest release's DMG when the address ends in
  // #download. Until GitHub answers, or if it doesn't, every link opens the release page.
  const releases = "https://github.com/yennster/differentialis/releases/download/";
  const title = document.getElementById("install-title");
  const hint = document.getElementById("install-hint");
  const starting = title && location.hash === "#download";
  const link = document.querySelector("[data-dmg]");
  const idle = title && [title.textContent, hint.textContent, link.textContent];

  function show([heading, before, download]) {
    title.textContent = heading;
    hint.textContent = before;
    link.textContent = download;
  }

  if (starting) {
    // A reload, or coming back later, shouldn't download it again.
    history.replaceState(null, "", location.pathname);
    show(["Your download is starting", "If it doesn't,", "download it here"]);
  }

  fetch("https://api.github.com/repos/yennster/differentialis/releases", {
    headers: { Accept: "application/vnd.github+json" },
    signal: AbortSignal.timeout(5000),
  })
    .then((response) => (response.ok ? response.json() : []))
    .then((list) => {
      for (const release of list) {
        const dmg = release.assets.find((asset) => asset.name.endsWith(".dmg"));
        if (!dmg || !dmg.browser_download_url.startsWith(releases)) continue;
        document.querySelectorAll("[data-version]").forEach((span) => { span.textContent = release.tag_name; });
        document.querySelectorAll("[data-dl]").forEach((a) => { a.href = "/install#download"; });
        document.querySelectorAll("[data-dmg]").forEach((a) => { a.href = dmg.browser_download_url; });
        if (starting) location.assign(dmg.browser_download_url);
        return;
      }
      throw new Error("No release with a DMG");
    })
    .catch(() => { if (starting) show(idle); });
})();
