// This demo reads only the sample data below. It never requests local files.
(() => {
  const en = document.documentElement.lang === "en";
  const title = document.getElementById("demo-name");
  const label = document.getElementById("demo-list");
  const back = document.getElementById("back");
  const rows = document.getElementById("rows");
  const mounts = document.querySelector(".mounts");
  const toggle = document.getElementById("hidden-files");
  const root = { title: title.textContent, label: label.textContent, entries: [...rows.children] };
  const files = [
    [["Coast.jpg", "2.6 MB"], ["Sunrise.jpg", "1.8 MB"], ["Forest.png", "3.2 MB"]],
    [["Brief.pdf", "460 KB"], ["Sketch.png", "1.4 MB"], ["Notes.txt", "5 KB"]],
    [["Piano.wav", "21 MB"], ["Waves.flac", "14 MB"], ["Wind.mp3", "6 MB"]],
    [["Winter.mov", "218 MB"], ["Spring.mp4", "46 MB"], ["Summer.mp4", "72 MB"]]
  ];
  let current = null;
  function file(name, size) {
    const li = document.createElement("li");
    const row = document.createElement("span");
    const icon = document.createElement("span");
    const meta = document.createElement("span");
    row.className = "file";
    icon.className = "file-icon";
    icon.append(document.getElementById("file-icon").content.cloneNode(true));
    meta.className = "file-size";
    meta.textContent = size;
    row.append(icon, name, meta);
    li.append(row);
    return li;
  }
  function render() {
    title.textContent = current ? current.textContent.trim() : root.title;
    label.textContent = current ? (en ? "Folder contents" : "目录内容") : root.label;
    back.hidden = !current;
    mounts.hidden = !!current;
    const items = current ? files[current.dataset.folder].map(([name, size]) => file(name, size)) : root.entries;
    rows.replaceChildren(...items);
    if (toggle.checked) rows.prepend(file(".index", "2 KB"));
  }
  document.querySelectorAll("[data-folder]").forEach(button => {
    button.addEventListener("click", () => {
      current = button;
      render();
      back.focus({ preventScroll: true });
    });
  });
  back.addEventListener("click", () => {
    const previous = current;
    current = null;
    render();
    previous?.focus({ preventScroll: true });
  });
  toggle.addEventListener("change", render);
  render();
})();
