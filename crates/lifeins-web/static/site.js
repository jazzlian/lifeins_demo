// 화면은 자바스크립트 없이도 모두 동작한다. 여기서는 기다림을 줄이는 일만 한다.
"use strict";

// 값을 바꾸면 바로 다시 계산한다: 같은 화면을 새 값으로 받아 와 [data-live] 부분만 갈아 끼운다
for (const form of document.querySelectorAll("form[data-live-form]")) {
  let timer;
  let latest;
  const refresh = async () => {
    const query = new URLSearchParams(new FormData(form));
    const url = `${form.dataset.liveForm || location.pathname}?${query}`;
    latest?.abort();
    latest = new AbortController();
    const targets = document.querySelectorAll("[data-live]");
    targets.forEach((t) => t.classList.add("updating"));
    try {
      const response = await fetch(url, { signal: latest.signal });
      if (!response.ok) throw new Error(String(response.status));
      const next = new DOMParser().parseFromString(await response.text(), "text/html");
      for (const target of targets) {
        const fresh = next.querySelector(`[data-live="${target.dataset.live}"]`);
        if (fresh) target.replaceChildren(...fresh.childNodes);
      }
      history.replaceState(null, "", url);
    } catch (error) {
      if (error.name === "AbortError") return;
      form.submit();
    }
    targets.forEach((t) => t.classList.remove("updating"));
  };
  form.addEventListener("change", () => {
    clearTimeout(timer);
    timer = setTimeout(refresh, 150);
  });
}

// 고른 값에 따라 이어지는 입력 칸을 보여 준다: <div data-when="이름=값">
const conditional = document.querySelectorAll("[data-when]");
const sync = () => {
  for (const box of conditional) {
    const [name, value] = box.dataset.when.split("=");
    const checked = document.querySelector(`[name="${name}"]:checked`) ?? document.querySelector(`select[name="${name}"]`);
    const show = checked?.value === value;
    box.hidden = !show;
    // 숨긴 칸은 필수 입력에서 빠지고 전송되지 않는다
    for (const input of box.querySelectorAll("input, select, textarea")) input.disabled = !show;
  }
};
if (conditional.length) {
  document.addEventListener("change", sync);
  sync();
}

// 한 번에 모두 고르기: <input data-check-all="이름 앞부분">
for (const all of document.querySelectorAll("[data-check-all]")) {
  const boxes = () => document.querySelectorAll(`input[type="checkbox"][name^="${all.dataset.checkAll}"]`);
  all.addEventListener("change", () => boxes().forEach((b) => (b.checked = all.checked)));
  document.addEventListener("change", () => (all.checked = [...boxes()].every((b) => b.checked)));
}

// 되돌릴 수 없는 일은 한 번 더 묻는다
document.addEventListener("submit", (event) => {
  const question = event.submitter?.dataset.confirm;
  if (question && !confirm(question)) {
    event.preventDefault();
    return;
  }
  // 두 번 눌러 같은 일이 두 번 처리되지 않게 한다
  const button = event.submitter;
  if (button && event.target.method === "post") setTimeout(() => (button.disabled = true));
});

for (const button of document.querySelectorAll("[data-print]")) button.addEventListener("click", () => print());
window.addEventListener("pageshow", (event) => {
  if (event.persisted) document.querySelectorAll("button[disabled]").forEach((b) => (b.disabled = false));
});

// 차트 풍선 도움말: 마우스를 올리거나 탭으로 옮기면 값을 보여 준다
for (const box of document.querySelectorAll(".chart-box")) {
  const tip = document.createElement("div");
  tip.className = "tip";
  tip.hidden = true;
  box.append(tip);
  const show = (mark) => {
    const [title, ...lines] = mark.dataset.tip.split("|");
    const head = document.createElement("span");
    head.textContent = title;
    tip.replaceChildren(head, ...lines.map((line, i) => {
      const row = document.createElement(i === 0 ? "strong" : "div");
      row.textContent = line;
      return row;
    }));
    tip.hidden = false;
    const area = mark.getBoundingClientRect();
    const frame = box.getBoundingClientRect();
    const half = tip.offsetWidth / 2;
    tip.style.left = `${Math.min(Math.max(area.left - frame.left + area.width / 2, half), frame.width - half)}px`;
    tip.style.top = `${Math.max(area.top - frame.top, tip.offsetHeight + 8)}px`;
  };
  for (const mark of box.querySelectorAll("[data-tip]")) {
    mark.addEventListener("pointerenter", () => show(mark));
    mark.addEventListener("focus", () => show(mark));
    mark.addEventListener("pointerleave", () => (tip.hidden = true));
    mark.addEventListener("blur", () => (tip.hidden = true));
  }
}
