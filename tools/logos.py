"""Контуры simple-icons (CC0) -> Swift: только M, L, C, Z в абсолютных координатах.

Запуск: /tmp/logos-venv/bin/python -I gen.py КАТАЛОГ_SVG > Logos.swift
"""
import re
import sys
from svgelements import Path, Move, Line, CubicBezier, QuadraticBezier, Arc, Close

src = sys.argv[1]


def path_of(name):
    s = open(f"{src}/{name}.svg", encoding="utf-8").read()
    d = re.search(r'<path d="([^"]+)"', s).group(1)
    return Path(d)


def f(x):
    return ("%.3f" % x).rstrip("0").rstrip(".")


def ops(p):
    out = []
    for seg in p:
        if isinstance(seg, Move):
            out.append(("m", [seg.end.x, seg.end.y]))
        elif isinstance(seg, Close):
            out.append(("z", []))
        elif isinstance(seg, Line):
            out.append(("l", [seg.end.x, seg.end.y]))
        elif isinstance(seg, CubicBezier):
            out.append(("c", [seg.control1.x, seg.control1.y, seg.control2.x, seg.control2.y, seg.end.x, seg.end.y]))
        elif isinstance(seg, QuadraticBezier):
            s0, c, e = seg.start, seg.control, seg.end
            c1 = (s0.x + 2 / 3 * (c.x - s0.x), s0.y + 2 / 3 * (c.y - s0.y))
            c2 = (e.x + 2 / 3 * (c.x - e.x), e.y + 2 / 3 * (c.y - e.y))
            out.append(("c", [c1[0], c1[1], c2[0], c2[1], e.x, e.y]))
        elif isinstance(seg, Arc):
            for cb in seg.as_cubic_curves():
                out.append(("c", [cb.control1.x, cb.control1.y, cb.control2.x, cb.control2.y, cb.end.x, cb.end.y]))
        else:
            raise SystemExit("незнакомый кусок: %r" % seg)
    return out


def swift(name, p):
    parts = []
    for k, a in ops(p):
        parts.append(k + " " + " ".join(f(x) for x in a) if a else k)
    body = " ".join(parts)
    lines = []
    while body:
        cut = body[:96]
        if len(body) > 96:
            cut = cut[:cut.rfind(" ")]
        lines.append(cut)
        body = body[len(cut):].lstrip()
    return "    static let %s = \"\"\"\n%s\n    \"\"\"" % (name, "\n".join("    " + l for l in lines))


print("""// СГЕНЕРИРОВАНО tools/logos.py - руками не править.
//
// Знаки Claude и OpenAI для строки меню (1.25.0). Контуры - из simple-icons
// 16.40.0 (лицензия CC0-1.0, https://simpleicons.org), поле 24x24, ось Y
// вниз, как в SVG. Здесь только M, L, C, Z в абсолютных координатах: дуги
// и квадратичные кривые переведены в кубические при генерации, чтобы
// разбор в приложении был в десять строк. Знаки - товарные знаки своих
// владельцев; приложение показывает их только рядом с лимитами этих же
// сервисов.
enum LogoPaths {""")
print(swift("claude", path_of("claude")))
print()
print(swift("openai", path_of("openai")))
print("""
    // Команды контура по порядку: буква и её числа.
    static func ops(_ s: String) -> [(Character, [Double])] {
        var out: [(Character, [Double])] = []
        for tok in s.split(whereSeparator: { $0 == " " || $0 == "\\n" }) {
            if let c = tok.first, c.isLetter {
                out.append((c, []))
            } else if let v = Double(tok), !out.isEmpty {
                out[out.count - 1].1.append(v)
            }
        }
        return out
    }
}""")
