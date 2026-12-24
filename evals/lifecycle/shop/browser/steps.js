"use strict";

// Does a scenario's steps in the page inside the frame, and leaves the first failure in the outer document.
function visible(element) {
  const box = element.getBoundingClientRect();
  const style = getComputedStyle(element);
  return box.width > 0 && box.height > 0 && style.visibility !== "hidden" && Number(style.opacity) > 0;
}

function see(page, { see: selector, text = "", without }) {
  const found = [...page.querySelectorAll(selector)];
  if (!found.length) return `${selector} is not on the page`;
  const shown = found.filter(visible).map((element) => element.innerText);
  if (!shown.length) return `${selector} is on the page but not visible`;
  if (!shown.some((words) => words.includes(text))) return `${selector} says ${JSON.stringify(shown[0])}, not ${JSON.stringify(text)}`;
  if (without && shown.some((words) => words.includes(without))) return `${selector} should not say ${JSON.stringify(without)}`;
  return null;
}

function no(page, { no: selector }) {
  return [...page.querySelectorAll(selector)].some(visible) ? `${selector} is visible and should not be` : null;
}

function type(page, { type: text, into }) {
  const field = page.querySelector(into);
  if (!field) return `${into} is not on the page`;
  // A person cannot type past a field's maxlength.
  field.value = field.maxLength > 0 ? text.slice(0, field.maxLength) : text;
  field.dispatchEvent(new Event("input", { bubbles: true }));
  field.dispatchEvent(new Event("change", { bubbles: true }));
  return null;
}

function click(page, { click: selector }) {
  const target = page.querySelector(selector);
  if (!target) return `${selector} is not on the page`;
  target.click();
  return null;
}

const DO = { see, no, type, click };

async function perform(page, steps) {
  for (const [index, step] of steps.entries()) {
    const kind = Object.keys(DO).find((name) => name in step);
    const problem = kind ? DO[kind](page, step) : `unknown step ${JSON.stringify(step)}`;
    if (problem) return `step ${index + 1}: ${problem}`;
    await new Promise((resolve) => setTimeout(resolve, 20));
  }
  return null;
}

window.addEventListener("load", async () => {
  const frame = document.querySelector("iframe");
  const steps = JSON.parse(document.querySelector("#steps").textContent);
  const reason = await perform(frame.contentDocument, steps).catch((error) => `the page broke: ${error.message}`);
  document.querySelector("#result").textContent = JSON.stringify({ reason });
});
