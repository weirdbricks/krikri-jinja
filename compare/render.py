#!/usr/bin/env python3
"""Renders compare/cases.json with real Jinja2; prints JSON lines:
{"name": ..., "output": ..., "error": ...}, plus "error_kind"
("undefined" or "runtime") on error lines; compare.py ignores it.
"""
import json
import re
import sys
from jinja2 import Environment, DictLoader, StrictUndefined, Undefined
from jinja2 import nodes
from jinja2.ext import Extension
from markupsafe import Markup

from common import ADDR


class SpacelessExtension(Extension):
    """Adds the `{% spaceless %}` tag, which Jinja2 itself never shipped (it is
    Django's), so the corpus can still diff the documented behavior ("remove
    the whitespace between HTML tags") against krikri-jinja.
    """

    tags = {"spaceless"}

    def parse(self, parser):
        lineno = next(parser.stream).lineno
        body = parser.parse_statements(("name:endspaceless",), drop_needle=True)
        return nodes.CallBlock(self.call_method("_render"), [], [], body).set_lineno(lineno)

    def _render(self, caller=None):
        return Markup(re.sub(r">\s+<", "><", caller()))


cases_path = sys.argv[1] if len(sys.argv) > 1 else "compare/cases.json"
with open(cases_path) as f:
    cases = json.load(f)

for case in cases:
    name = case["name"]
    env_opts = case.get("env", {})
    extensions = ["jinja2.ext.do", SpacelessExtension]
    # `{% trans %}` only exists once the documented i18n extension is on.
    if env_opts.get("i18n"):
        extensions.append("jinja2.ext.i18n")
    env = Environment(
        loader=DictLoader(case.get("templates", {})),
        extensions=extensions,
        trim_blocks=env_opts.get("trim_blocks", False),
        lstrip_blocks=env_opts.get("lstrip_blocks", False),
        keep_trailing_newline=env_opts.get("keep_trailing_newline", False),
        autoescape=env_opts.get("autoescape", False),
        undefined=StrictUndefined if env_opts.get("undefined") == "strict" else Undefined,
    )
    if env_opts.get("finalize") == "mark_none":
        env.finalize = lambda v: "~" if v is None else v
    if env_opts.get("i18n"):
        # documented no-op gettext backend, so a trans block renders its body
        env.install_null_translations()
        env.policies["ext.i18n.trimmed"] = env_opts.get("i18n_trimmed", False)
    try:
        template = env.from_string(case["template"])
        output = template.render(case["data"])
        # object addresses can never match; zero the digits while keeping the
        # prefix's case (a filter may have uppercased the whole repr) so the
        # result matches the fixed 0x0 the engine prints
        output = ADDR.sub(r"\g<1>0", output)
        print(json.dumps({"name": name, "output": output, "error": None}))
    except Exception as e:  # noqa: BLE001 - we record errors as results
        error_kind = "undefined" if type(e).__name__ == "UndefinedError" else "runtime"
        print(json.dumps({"name": name, "output": None, "error": f"{type(e).__name__}: {e}",
                          "error_kind": error_kind}))
