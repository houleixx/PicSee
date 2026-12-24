(() => {
  // Without JavaScript, keep the browser's normal focus-visible behavior.
  const root = document.documentElement;
  const reset = () => root.classList.add("hide-focus");
  reset();
  window.addEventListener("pagehide", reset);
  window.addEventListener("pointerdown", reset, true);
  window.addEventListener("keydown", event => {
    if (event.key === "Tab" && !event.ctrlKey && !event.metaKey && !event.altKey) {
      root.classList.remove("hide-focus");
    }
  }, true);
})();
