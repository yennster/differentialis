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
    list.addEventListener(type, loadAll, { once: true, passive: true });
  }

  // Point Download at the newest release's DMG; without this it opens the release page.
  const releases = "https://github.com/yennster/differentialis/releases/download/";
  fetch("https://api.github.com/repos/yennster/differentialis/releases", {
    headers: { Accept: "application/vnd.github+json" },
  })
    .then((response) => (response.ok ? response.json() : []))
    .then((list) => {
      for (const release of list) {
        const dmg = release.assets.find((asset) => asset.name.endsWith(".dmg"));
        if (!dmg || !dmg.browser_download_url.startsWith(releases)) continue;
        document.querySelectorAll("[data-dl]").forEach((a) => { a.href = dmg.browser_download_url; });
        document.querySelectorAll("[data-version]").forEach((span) => { span.textContent = release.tag_name; });
        return;
      }
    })
    .catch(() => {});
})();
