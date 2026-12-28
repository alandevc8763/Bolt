for (const a of document.querySelectorAll("[data-language]"))
  a.addEventListener("click", () => { try { localStorage.setItem("bolt-language", a.dataset.language); } catch {} });

for (const b of document.querySelectorAll(".command button")) {
  const label = b.textContent;
  b.addEventListener("click", async () => {
    const code = b.parentElement.querySelector("code");
    try {
      await navigator.clipboard.writeText(code.textContent);
      b.textContent = b.dataset.done;
      setTimeout(() => { b.textContent = label; }, 1800);
    } catch {
      getSelection().selectAllChildren(code); // ready for ⌘C
    }
  });
}

const contents = document.querySelector(".guide nav");
if (contents) {
  const narrow = matchMedia("(max-width: 900px)"), box = contents.querySelector("details");
  const fit = () => { box.open = !narrow.matches; };
  fit();
  narrow.addEventListener("change", fit);
  box.querySelector("summary").addEventListener("click", e => { if (!narrow.matches) e.preventDefault(); });
  const links = new Map([...contents.querySelectorAll("a")].map(a => [decodeURIComponent(a.hash.slice(1)), a]));
  const heads = [...links.keys()].map(id => document.getElementById(id));
  const mark = () => {
    const now = heads.filter(h => h.getBoundingClientRect().top < 120).pop();
    for (const [id, a] of links) {
      if (now?.id !== id) a.removeAttribute("aria-current");
      else if (!a.hasAttribute("aria-current")) {
        a.setAttribute("aria-current", "true");
        // Scrolls the list only, never the page.
        if (!narrow.matches) contents.scrollTop = a.offsetTop - contents.clientHeight / 2;
      }
    }
  };
  addEventListener("scroll", mark, { passive: true });
  mark();
}
