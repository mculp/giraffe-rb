"use strict";

const LINES = [
  { name: "Oat milk", cents: 250, quantity: 2 },
  { name: "Rye bread", cents: 500, quantity: 1 },
  { name: "Olive oil", cents: 2000, quantity: 1 },
];
const PERCENT = { WELCOME10: 10, STAFF25: 25 };
const state = { code: null };

const find = (selector) => document.querySelector(selector);
const money = (cents) => `${cents < 0 ? "-" : ""}$${(Math.abs(cents) / 100).toFixed(2)}`;
const subtotal = () => LINES.reduce((sum, line) => sum + line.cents * line.quantity, 0);
const discount = () => (state.code ? Math.floor((subtotal() * PERCENT[state.code]) / 100) : 0);

function row(className, label, cents) {
  const item = document.createElement("li");
  const name = document.createElement("span");
  const amount = document.createElement("span");
  item.className = className;
  name.textContent = label;
  amount.textContent = money(cents);
  item.append(name, " ", amount);
  return item;
}

function render() {
  find("#lines").replaceChildren(...LINES.map((line) => row("line", `${line.quantity} x ${line.name}`, line.cents * line.quantity)));
  const taken = state.code ? [row("discount", `Discount (${state.code})`, -discount())] : [];
  find("#summary").replaceChildren(row("subtotal", "Subtotal", subtotal()), ...taken, row("total", "Total", subtotal() - discount()));
}

find("#discount-form").addEventListener("submit", (event) => {
  event.preventDefault();
  const code = find("#code").value.trim().toUpperCase();
  state.code = PERCENT[code] ? code : null;
  find("#message").textContent = state.code ? `${code} applied` : "That code is not valid";
  render();
});

render();
