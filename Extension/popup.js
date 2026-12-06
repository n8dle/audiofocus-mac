const box = document.getElementById("on");
browser.storage.local.get({ enabled: true }).then(({ enabled }) => { box.checked = enabled; });
box.addEventListener("change", () => browser.storage.local.set({ enabled: box.checked }));
