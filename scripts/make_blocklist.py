"""Converts Adblock Plus filter lists (EasyList and friends) to Safari content-blocker JSON.

Usage: python make_blocklist.py out.json list1.txt [net:list2.txt ...]

A "net:" list only adds plain "||host^" blocks (ad and popup servers); its other rules are
skipped, which keeps the total small enough for Safari to compile.

Only the rule kinds Safari can express safely are kept:
  ||domain/path^$options     block requests
  @@||domain/path^$options   allow requests (exceptions)
  ##selector                 hide elements everywhere
  a.com,b.com##selector      hide elements on some sites
Everything else (regex rules, scriptlets, extended CSS) is skipped.
"""
import json
import re
import sys
from collections import defaultdict

MAX_RULES = 140000  # Safari 15+ allows 150k per blocker
CHUNK = 250

TYPES = {
    "script": "script", "image": "image", "stylesheet": "style-sheet", "css": "style-sheet",
    "font": "font", "media": "media", "subdocument": "document", "frame": "document",
    "popup": "popup", "xmlhttprequest": "raw", "xhr": "raw", "other": "raw",
    "websocket": "raw", "ping": "raw",
}
PAGE_EXCEPTIONS = {"document"}  # whole-site allow; elemhide-style ones are skipped
BAD_CSS = (":-abp", ":has-text", ":xpath", ":upward", ":remove", ":style", ":matches-",
           ":min-text", ":watch-attr", ":contains", ":if", ":nth-ancestor", ":others", "{", "}", "\\")
DOMAIN = re.compile(r"^[a-z0-9.-]+\.[a-z0-9-]+$")
HOST_ONLY = re.compile(r"^\|\|[a-z0-9.-]+\.[a-z0-9-]+\^?(\$.*)?$")
HOST_PREFIX = r"^[^:]+://+([^:/]+\.)?"


def url_filter(pattern):
    """'||ads.example.com^' -> regex Safari accepts (no alternation, no braces)."""
    body = pattern[2:].rstrip("|")
    if not body or body.startswith(("*", "^")):
        return None
    out = []
    for ch in body:
        if ch == "*":
            out.append(".*")
        elif ch == "^":
            out.append("[/:?&=]")
        elif ch in ".+?()[]{}|\\$":
            out.append("\\" + ch)
        else:
            out.append(ch)
    return HOST_PREFIX + "".join(out)


def domains(spec, sep):
    yes, no = [], []
    for d in spec.split(sep):
        d = d.strip().lower()
        neg = d.startswith("~")
        d = d.lstrip("~")
        if not DOMAIN.match(d):
            return None, None
        (no if neg else yes).append("*" + d)
    return yes, no


def network_rule(line):
    allow = line.startswith("@@")
    if allow:
        line = line[2:]
    if not line.startswith("||"):
        return None
    pattern, opts = line, ""
    if "$" in line:
        pattern, opts = line.rsplit("$", 1)
    trigger = {}
    types, page_exception = [], False
    for opt in filter(None, opts.split(",")):
        opt = opt.strip().lower()
        if opt in ("third-party", "3p", "~first-party", "~1p"):
            trigger["load-type"] = ["third-party"]
        elif opt in ("~third-party", "~3p", "first-party", "1p"):
            trigger["load-type"] = ["first-party"]
        elif opt in TYPES:
            types.append(TYPES[opt])
        elif not allow and opt in ("doc", "document"):
            types += ["document", "popup"]  # stop scam/ad pages from opening at all
        elif opt == "all":
            continue
        elif allow and opt in PAGE_EXCEPTIONS:
            page_exception = True
        elif opt.startswith("domain="):
            yes, no = domains(opt[7:], "|")
            if yes is None or (yes and no):
                return None
            trigger["if-domain" if yes else "unless-domain"] = yes or no
        elif opt in ("important", "match-case"):
            continue
        else:
            return None  # an option Safari can't honour
    if page_exception:
        host = pattern[2:].rstrip("^|/")
        if not DOMAIN.match(host.lower()):
            return None
        return {"trigger": {"url-filter": ".*", "if-domain": ["*" + host.lower()]},
                "action": {"type": "ignore-previous-rules"}}
    regex = url_filter(pattern)
    if regex is None:
        return None
    trigger["url-filter"] = regex
    if types:
        trigger["resource-type"] = sorted(set(types))
    return {"trigger": trigger, "action": {"type": "ignore-previous-rules" if allow else "block"}}


def good_selector(sel):
    if sel.startswith(("+js(", "^")):  # uBlock scriptlets and HTML filters
        return False
    return sel and not any(b in sel for b in BAD_CSS) and sel.count("(") == sel.count(")")


def convert(lines, net_lines=()):
    block, allow = [], []
    generic = []
    specific = defaultdict(list)
    seen = set()
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith(("!", "[")) or not line.isascii():
            continue
        if line in seen:
            continue
        seen.add(line)
        if "#@#" in line or "#?#" in line or "#$#" in line or "#%#" in line or "$$" in line:
            continue
        if "##" in line:
            site, sel = line.split("##", 1)
            if not good_selector(sel):
                continue
            if not site:
                generic.append(sel)
                continue
            yes, no = domains(site, ",")
            if yes:  # sites with "~" exclusions just keep the positive ones
                specific[tuple(sorted(yes))].append(sel)
            continue
        rule = network_rule(line)
        if rule:
            (allow if rule["action"]["type"] == "ignore-previous-rules" else block).append(rule)

    known = {r["trigger"]["url-filter"] for r in block}
    for raw in net_lines:
        line = raw.strip().lower()
        if not HOST_ONLY.match(line):
            continue
        rule = network_rule(line)
        if rule and rule["action"]["type"] == "block" and rule["trigger"]["url-filter"] not in known:
            known.add(rule["trigger"]["url-filter"])
            block.append(rule)

    hide = []
    for i in range(0, len(generic), CHUNK):
        hide.append({"trigger": {"url-filter": ".*"},
                     "action": {"type": "css-display-none", "selector": ", ".join(generic[i:i + CHUNK])}})
    site_hide = []
    for sites, sels in specific.items():
        for i in range(0, len(sels), CHUNK):
            site_hide.append({"trigger": {"url-filter": ".*", "if-domain": list(sites)},
                              "action": {"type": "css-display-none", "selector": ", ".join(sels[i:i + CHUNK])}})

    # Trim site-specific hiding first, then blocking; exceptions always stay (they come last).
    room = MAX_RULES - len(allow) - len(hide)
    block = block[:room]
    site_hide = site_hide[:max(0, room - len(block))]
    rules = hide + block + site_hide + allow
    return rules, dict(block=len(block), allow=len(allow), generic=len(generic),
                                   site_hide=len(site_hide))


def main():
    out, sources = sys.argv[1], sys.argv[2:]
    lines, net_lines = [], []
    for path in sources:
        target = net_lines if path.startswith("net:") else lines
        with open(path.removeprefix("net:"), encoding="utf-8", errors="ignore") as f:
            target += f.read().splitlines()
    rules, stats = convert(lines, net_lines)
    with open(out, "w", encoding="utf-8") as f:
        json.dump(rules, f, separators=(",", ":"))
    print(f"{len(rules)} rules", stats)
    if len(rules) < 1000:
        sys.exit("too few rules, the lists probably failed to download")


if __name__ == "__main__":
    main()
