#!/usr/bin/env python3
"""Differential gap-closure generator: builds >=1500 templates and compares
real Jinja2 with krikri-jinja in one renderer process per engine.

Usage:
    python3 compare/gen_gap_cases.py            # generate, render, diff
    python3 compare/gen_gap_cases.py --emit     # print the cases JSON
"""
import json
import os
import subprocess
import sys
import tempfile
import time

cases = []
_seen = set()


def add(name, template, data=None, **env):
    if name in _seen:
        i = 2
        while f"{name}#{i}" in _seen:
            i += 1
        name = f"{name}#{i}"
    _seen.add(name)
    case = {"name": name, "template": template, "data": data or {}}
    if env:
        case["env"] = env
    cases.append(case)


def urlize_case(text, name=None):
    add(name or "urlize " + text, "{{ u | urlize }}", {"u": text})


# -- urlize: hosts, schemes, punctuation, email, HTML and extras ------------
hosts = [
    "example.com", "example.org", "example.net", "example.edu", "example.gov",
    "example.mil", "example.int", "example.info", "example.biz", "example.co",
    "example.io", "example.de", "example.uk", "example.travel", "example.c",
    "a.b", "a.bc", "ab.cd", "a-b.cd", "-a.cd", "a-.cd", "a_b.cd", "a..cd",
    ".a.cd", "a.cd.", "a.b.cd", "ab.example.com", "a.example.com",
    "www.example.com", "www.a.b", "www.a.bc", "www.a.com", "www.example.co",
    "localhost", "localhost:80", "LOCALHOST", "myhost", "my_host", "my-host",
    "1.2.3.4", "1.2.3", "1.2.3.4.5", "255.255.255.255", "999.999.999.999",
    "01.02.03.04", "1234.1.1.1", "[::1]", "[::]", "[:::]", "[1:2]",
    "[1:2:3:4:5:6:7:8]", "[::ffff:1.2.3.4]", "[abc]", "::1", "user@example.com",
    "user:pass@example.com", "@example.com", "example.com@", "example.com:80",
    "example.com:0", "example.com:65536", "example.com:123456", "example.com:abc",
    "example.com:", "example.com/path", "example.com?x=1", "example.com#f",
    "bücher.de", "例え.jp", "a.例え", "xn--bcher-kva.de", "a.xn--p1ai",
    "a.xn--a", "a.рф", "a+b.com",
]
schemes = ["http://", "https://", "HTTP://", "HTTPS://", "ftp://", "FTP://",
           "mailto:", "MAILTO:", "www.", "WWW.", ""]
seeds = []
for scheme in schemes:
    for host in hosts:
        seeds.append(scheme + host)
for s in list(seeds[:220]):
    if "mailto:" in s or "MAILTO:" in s:
        continue
    for pre, suf in [("(", ")"), (".", ","), ("<", ">"), ("[", "]"), ('"', '"'),
                     ("", "!"), ("", ";"), ("", "?"), ("", "]"), ("(", ".")]:
        seeds.append(pre + s + suf)
emails = [
    "a@b.c", "a@b.co", "a@b.cd", "a@b.c1", "a@b.1c", "a@1.2", "a@1.2.3",
    "a@b", "a@b.", "a.b@c.d", "a+b@c.d", "a_b@c.d", "a-b@c.d", "a@b-c.d",
    "a@b_c.d", "a@-b.cd", "a@b-.cd", "a@.com", "@b.com", "a@.b", "a@b..cd",
    "a@b.c.", "a@b.c,", "(a@b.com)", "a@b.com!", "a@b.com;", "a@b.com)",
    "a@b.com]", "a@b.com:80", "a@b.com/x", "ü@b.com", "a@bücher.de",
    "a@例え.jp", "a@b.c-d", "a@b.c_d", "a@b.c+d", "a@_b.cd", "a@b._cd",
    "a@--b.cd", "a@b--.cd", "a@b.c.d", "a..b@c.d", ".a@b.cd", "a.@b.cd",
    "-a@b.cd", "+a@b.cd", "a%@b.cd", "a!b@c.d", "a/b@c.d", "a?b@c.d",
    "a#b@c.d", "a:b@c.d",
]
seeds.extend(emails)
for ch in list(".,;:!?)]}'\"`<[{(-_/*&+=@~|^%$#") + ["\u00a0"]:
    seeds.append(ch + "http://example.com")
    seeds.append("http://example.com" + ch)
seeds += [
    "<a href='x'>http://example.com</a>", "<b>x http://example.com</b>",
    "x HTTP://EXAMPLE.COM", "x http://example.com/a b", "x http://a.b",
    "x https://user:pass@example.com", "x http://example.com/a_b",
    "http://example.com/a?b=c&d=e", "http://x.com?a=<b>", "http://x.com/a<b>>",
    "http://example.com/a)b", "http://example.com/a[b", "http://example.com/a'b",
    "((http://example.com))", "foo(http://example.com)bar",
    "a.http://example.com", "x:http://example.com", "http://example.com/path)",
    "http://example.com/path]", "www.example.com)", "example.com)",
    "a@b.com)", "http://example.com/?q='x'",
]
for s in seeds:
    urlize_case(s)
for s in ["ftp://example.com", "ftp://a.b", "ftp://user@example.com",
          "ftp://localhost", "custom://example.com", "custom://a.b",
          "ftp://", "FTP://example.com", "mailto:a@b.com"]:
    add("urlize extra " + s, "{{ u | urlize(extra_schemes=['ftp://','custom://']) }}", {"u": s})
for s, kwargs in [
    ("http://example.com", "5, true, '_blank'"),
    ("http://example.com", "rel='nofollow'"),
    ("a@b.com", "target='_blank'"),
]:
    add(f"urlize opts {kwargs} {s}",
        "{{ u | urlize(" + kwargs + ") }}", {"u": s})

# -- call blocks, tuple tests, in errors, slices, globals, ranges -----------
GAP_TEMPLATES = [
    "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a, b=3) m() %}{{ a }}-{{ b }}{% endcall %}",
    "{% macro m() %}{{ caller(7) }}{% endmacro %}{% call(a, b=3) m() %}{{ a }}-{{ b }}{% endcall %}",
    "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a=1, b=2) m() %}{{ a }}-{{ b }}{% endcall %}",
    "{% macro m() %}{{ caller() }}{% endmacro %}{% call m(caller=1) %}x{% endcall %}",
    "{% macro m() %}{{ caller() }}{% endmacro %}{% call m(a=1, caller=2) %}x{% endcall %}",
    "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a=1, b) m() %}x{% endcall %}",
    "{{ x is eq y }}", "{{ x is eq ((1,2)) }}", "{{ 1 is eq ((1,2)) }}",
    "{{ 1 is eq (1,) }}", "{{ 1 is eq () }}", "{{ 1 is in (1,2) }}",
    "{{ x is eq (1,2) }}", "{{ x is sameas y }}", "{{ 1 is sameas y }}",
    "{% macro m(a,b) %}{% endmacro %}{{ m.arguments is sameas m.arguments }}",
    "{% macro m(a,b) %}{% endmacro %}{{ x is sameas m.arguments }}",
    "{{ 1 in none }}", "{{ x in none }}", "{{ 1 in true }}", "{{ x in 5 }}",
    "{{ 1 in 1.5 }}", "{{ x in 'abc' }}", "{{ [1] in {} }}", "{{ {} in {} }}",
    "{{ (1,[2]) in {} }}", "{{ x in y }}", "{{ x in [1] }}", "{{ x in [] }}",
    "{{ x in {} }}", "{{ x in range(0) }}", "{{ x in range(3) }}",
    "{{ 1 in range(3) }}", "{{ range(3) in range(3) }}",
    "{{ x is divisibleby 2 }}", "{{ 4 is divisibleby x }}",
    "{{ {'a':1}[0:1] }}", "{{ {'a':1}[0:1] | default('d') }}",
    "{{ {'a':1}[1:2] }}", "{{ {'a':1}[-1:] }}", "{{ {'a':1}['a':] }}",
    "{{ {'a':1}[::0] }}", "{{ [1,2,3][-1] }}", "{{ [1,2,3][-5] }}",
    "{{ [1,2,3][5] }}", "{{ [1,2,3][-5] | default('d') }}",
    "{{ (1,2,3)[-5] }}", "{{ (1,2,3)[5] }}", "{{ 'abc'[-5] }}",
    "{{ 'abc'[5] }}", "{{ range(5)[-1] }}", "{{ range(5)[-9] }}",
    "{{ range(5)[9] }}", "{{ range(5)[-9] | default('d') }}",
    "{{ range }}", "{{ dict }}", "{{ lipsum }}", "{{ cycler }}", "{{ joiner }}",
    "{{ namespace }}", "{{ range|string }}", "{{ [range, dict] }}",
    "{{ range is callable }}", "{{ range == range }}", "{{ range == dict }}",
    "{{ range is sameas range }}", "{{ cycler is sameas joiner }}",
    "{{ range(3) }}", "{{ range(1,5) }}", "{{ range(1,10,2) }}",
    "{{ range(5,0,-1) }}", "{{ range(3) == range(0,3,1) }}",
    "{{ range(0,4,2) == range(0,5,2) }}", "{{ range(0) == range(5,1) }}",
    "{{ range(3) < range(4) }}", "{{ 2 in range(3) }}", "{{ 3 in range(3) }}",
    "{{ 2.0 in range(3) }}", "{{ 2.5 in range(3) }}", "{{ false in range(3) }}",
    "{{ 'a' in range(3) }}", "{{ [1] in range(3) }}",
    "{{ range(0) or 'empty' }}", "{{ range(1) or 'empty' }}",
    "{{ range(3) + range(2) }}", "{{ range(3) * 2 }}", "{{ 2 * range(3) }}",
    "{{ range(3)[1] }}", "{{ range(3)[-1] }}", "{{ range(10)[2:5] }}",
    "{{ range(10)[2:8:2] }}", "{{ range(10)[::-1] }}", "{{ range(10)[::3] }}",
    "{{ range(10)[-1:-5:-1] }}", "{{ range(10)[8:2] }}",
    "{{ range(10)[8:2:-1] }}", "{{ range(10)[0:100] }}",
    "{{ range(10)[-100:] }}", "{{ range(10)[2:5] == range(2,5) }}",
    "{{ range(10)[1:2:3] }}", "{{ range(0,10,3)[::-1] }}",
    "{{ range(0,10,3)[:27] }}", "{{ range(10,0,-3)[::-1] }}",
    "{{ range(10)[2:5:3] }}", "{{ range(0)[::-1] }}", "{{ range(0)[::2] }}",
    "{{ range(0,10,3)[::-2] }}", "{{ range(10,0,-3)[::-2] }}",
    "{{ range(3) is sequence }}", "{{ range(3) is iterable }}",
    "{{ range(3) is mapping }}", "{{ range(3) is number }}",
    "{{ range(3) is string }}", "{{ range(3) is callable }}",
    "{{ range(3) is defined }}", "{{ range(3) is none }}",
    "{{ range(3) is even }}", "{{ range(3) is lower }}",
    "{{ range(3)|list }}", "{{ range(3)|length }}", "{{ range(3)|last }}",
    "{{ range(3)|first }}", "{{ range(3)|join(',') }}",
    "{{ range(3)|reverse|list }}", "{{ range(3)|sort }}",
    "{{ range(3)|map('string')|list }}", "{{ range(3)|select('odd')|list }}",
    "{{ range(3)|sum }}", "{{ range(3)|min }}", "{{ range(3)|max }}",
    "{{ range(3)|batch(2)|list }}", "{{ range(3)|slice(2)|list }}",
    "{{ range(3)|tojson }}", "{{ range(3)|string }}", "{{ range(3)|int }}",
    "{{ range(3)|float }}", "{{ range(3)|abs }}", "{{ range(3)|round }}",
    "{{ range(3)|capitalize }}", "{{ range(3)|trim }}",
    "{{ range(3)|escape }}", "{{ range(3)|pprint }}",
    "{{ range(3)|wordcount }}", "{{ range(3)|filesizeformat }}",
    "{{ range(3)|default('x') }}", "{{ [range(3)] }}",
    "{{ {'a': range(3)} }}", "{{ range(3).start }}", "{{ range(3).stop }}",
    "{{ range(3).step }}", "{{ range(3).index(1) }}",
    "{{ range(3).index(5) }}", "{{ range(3).count(1) }}",
    "{{ range(3).count(5) }}", "{{ range(3).index() }}",
    "{{ range(10**12)|length }}", "{{ 5 in range(10**12) }}",
    "{{ range(10**12)[-1] }}", "{{ range(10**12)|first }}",
    "{{ range(10**12)|last }}", "{{ range(10**12)[5:10] }}",
    "{{ range(10**12)[::1000000000] }}",
    "{% for i in range(3) %}{{ loop.index }}:{{ i }},{{ loop.length }},{{ loop.first }},{{ loop.last }};{% endfor %}",
    "{% for i in range(2) recursive %}{{ i }}{% if i > 0 %}{{ loop(range(i)) }}{% endif %}{% endfor %}",
    "{% set a, b = range(2) %}{{ a }}{{ b }}",
    "{{ range(2, 10, 0) }}", "{{ range(1.5) }}", "{{ range('a') }}",
    "{{ range(true) }}", "{{ range(3, none) }}", "{{ range(3, stop=4) }}",
    "{{ range() }}", "{{ range(1,2,3,4) }}", "{{ range(3)[1:2:0] }}",
    "{{ range(3)[1.5:2] }}", "{{ range(3)[none:2] }}",
    "{{ range(3)[:none] }}", "{{ range(3)[::none] }}",
    "{% for i in range(5,0,-1) %}{{ i }}{% endfor %}",
]
for t in GAP_TEMPLATES:
    add("gap " + t, t)
    if "sameas" not in t:
        add("gap strict " + t, t, undefined="strict")

for name, t, data in [
    ("tuple vars", "{{ x is eq y }}|{{ x is sameas y }}", {"x": [1, 2], "y": [1, 2]}),
    ("tuple parens", "{{ x is eq ((1,2)) }}", {"x": [1, 2]}),
    ("tuple macro args", "{% macro m(a,b) %}{% endmacro %}{{ x is sameas m.arguments }}", {"x": [1, 2]}),
    ("in right undefined strict", "{{ x in y }}", None),
    ("call default expr", "{% macro m() %}{{ caller() }}{% endmacro %}{% call(a, b=x) m() %}{{ a }}-{{ b }}{% endcall %}", {"x": 7}),
]:
    add(name, t, data, **({"undefined": "strict"} if "strict" in name else {}))


def main():
    if "--emit" in sys.argv:
        json.dump(cases, sys.stdout)
        return 0
    if len(cases) < 1500:
        raise SystemExit(f"generator produced only {len(cases)} cases")
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    tmp = tempfile.mkdtemp(prefix="kj-gap-gen-")
    cases_path = os.path.join(tmp, "cases.json")
    py_path = os.path.join(tmp, "py.jsonl")
    cr_path = os.path.join(tmp, "cr.jsonl")
    with open(cases_path, "w") as f:
        json.dump(cases, f)
    start = time.monotonic()
    with open(py_path, "w") as out:
        subprocess.run([sys.executable, os.path.join(root, "compare", "render.py"),
                        cases_path], stdout=out, check=True)
    binary = os.path.join(tmp, "render-cr")
    subprocess.run(["crystal", "build", os.path.join(root, "compare", "render.cr"),
                    "-o", binary], check=True)
    with open(cr_path, "w") as out:
        subprocess.run([binary, cases_path], stdout=out, check=True)
    elapsed = time.monotonic() - start
    print(f"generated {len(cases)} cases, rendered both engines in {elapsed:.1f}s")
    res = subprocess.run([sys.executable, os.path.join(root, "compare", "compare.py"),
                          py_path, cr_path])
    return res.returncode


if __name__ == "__main__":
    sys.exit(main())
