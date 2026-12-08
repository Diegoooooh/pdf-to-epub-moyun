const REV_SUB_SUP: Record<string, string> = {
  "₀": "0", "₁": "1", "₂": "2", "₃": "3", "₄": "4",
  "₅": "5", "₆": "6", "₇": "7", "₈": "8", "₉": "9",
  "₊": "+", "₋": "-", "₌": "=", "₍": "(", "₎": ")",
  "⁰": "0", "¹": "1", "²": "2", "³": "3", "⁴": "4",
  "⁵": "5", "⁶": "6", "⁷": "7", "⁸": "8", "⁹": "9",
  "⁺": "+", "⁻": "-", "⁼": "=", "⁽": "(", "⁾": ")",
  "ⁿ": "n", "ⁱ": "i"
};

function toAsciiSubSup(s: string): string {
  return [...s].map((c) => REV_SUB_SUP[c] ?? c).join("");
}

export function renderKindleInlineHTML(raw: string): string {
  let out = raw
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");

  out = out.replace(/\[\[u:([^\]]+)\]\]/g, "<u>$1</u>");
  out = out.replace(/([A-Za-zα-ωΑ-Ω])\u0304/g, '<span class="math-bar">$1</span>');
  out = out.replace(
    /([A-Za-zα-ωΑ-Ω])([₀₁₂₃₄₅₆₇₈₉₊₋₌₍₎]+)/g,
    (_, v, sub) => `<i class="math-var">${v}</i><sub class="math-sub">${toAsciiSubSup(sub)}</sub>`
  );
  out = out.replace(
    /([A-Za-z0-9α-ωΑ-Ω)])([⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿⁱ]+)/g,
    (_, b, sup) => {
      const base = /^[A-Za-zα-ωΑ-Ω]$/.test(b) ? `<i class="math-var">${b}</i>` : b;
      return `${base}<sup class="math-sup">${toAsciiSubSup(sup)}</sup>`;
    }
  );
  out = out.replace(
    /([^\s，。、；：（）()=+\-×÷<>,]{1,36})\u2044([^\s，。、；：（）()=+\-×÷<>,]{1,36})/g,
    '<span class="math-frac"><span class="math-num">$1</span><span class="math-den">$2</span></span>'
  );
  return out;
}
