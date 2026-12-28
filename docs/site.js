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
