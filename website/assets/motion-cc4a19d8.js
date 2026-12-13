(() => {
  if (!window.IntersectionObserver || !matchMedia("(prefers-reduced-motion: no-preference)").matches) return;

  const observer = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      observer.unobserve(entry.target);
      entry.target.classList.add("is-revealed");
    }
  }, { rootMargin: "0px 0px -40px" });

  document.querySelectorAll(".story").forEach(story => observer.observe(story));
})();
