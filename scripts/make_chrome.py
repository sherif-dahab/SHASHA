"""Builds the Shasha Block Chrome extension's generated files from Adblock Plus filter lists.

Usage: python make_chrome.py OUT_DIR list1.txt [privacy:list2.txt ...]

A "privacy:" list (EasyPrivacy) only contributes network rules, kept in their own ruleset.

Writes into OUT_DIR:
  rules_core.json   network rules for declarativeNetRequest (fits Chrome's guaranteed 30k)
  rules_extra.json  the rest (enabled when Chrome's shared rule pool has room)
  rules_privacy.json  tracker blocking from the "privacy:" lists
  generic.css       element hiding for every site
  cosmetic.json     element hiding per site: {"example.com": ["selector", ...]}
  scriptlets.json   uBlock-style page fixes per site (mostly anti-adblock defusers):
                    {"example.com": [["set-constant", "adblock", "false"], ...]}
Site keys may be "name.*", meaning that name under any top-level domain.
"""
import json
import re
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from make_blocklist import DOMAIN, domains, good_selector  # noqa: E402

CORE_LIMIT = 29000
ENTITY = re.compile(r"^[a-z0-9.-]+\.\*$")   # "example.*"
SCRIPTLETS = {   # uBlock name and aliases -> the name background.js implements
    "set-constant": "set-constant", "set": "set-constant",
    "abort-on-property-read": "aopr", "aopr": "aopr",
    "abort-on-property-write": "aopw", "aopw": "aopw",
    "abort-current-script": "acs", "acs": "acs", "abort-current-inline-script": "acs", "acis": "acs",
    "no-settimeout-if": "nostif", "nostif": "nostif", "prevent-settimeout": "nostif",
    "no-setinterval-if": "nosiif", "nosiif": "nosiif", "prevent-setinterval": "nosiif",
    "addeventlistener-defuser": "aeld", "aeld": "aeld", "prevent-addeventlistener": "aeld",
    "set-cookie": "set-cookie",
    "set-local-storage-item": "set-local-storage-item",
    "set-session-storage-item": "set-session-storage-item",
    "remove-class": "remove-class", "rc": "remove-class",
    "remove-attr": "remove-attr", "ra": "remove-attr",
    "prevent-fetch": "prevent-fetch", "no-fetch-if": "prevent-fetch",
}


def site_keys(spec):
    """'a.com,~b.com,c.*' -> ['a.com', 'c.*'] (exclusions dropped); None if malformed."""
    keys = []
    for d in spec.split(","):
        d = d.strip().lower()
        if d.startswith("~"):
            continue
        if not (DOMAIN.match(d) or ENTITY.match(d)):
            return None
        keys.append(d)
    return keys


def scriptlet(text):
    """'set, adblock, false' -> ['set-constant', 'adblock', 'false'] or None."""
    args, cur, esc = [], "", False
    for ch in text:
        if esc:
            cur += ch
            esc = False
        elif ch == "\\":
            esc = True
        elif ch == ",":
            args.append(cur.strip())
            cur = ""
        else:
            cur += ch
    args.append(cur.strip())
    args = [a[1:-1] if len(a) > 1 and a[0] == a[-1] and a[0] in "'\"" else a for a in args]
    name = SCRIPTLETS.get(args[0].lower().removesuffix(".js"))
    return [name] + args[1:] if name else None
ALL_TYPES = ["main_frame", "sub_frame", "stylesheet", "script", "image", "font", "object",
             "xmlhttprequest", "ping", "media", "websocket", "other"]
TYPES = {
    "script": ["script"], "image": ["image"], "stylesheet": ["stylesheet"], "css": ["stylesheet"],
    "font": ["font"], "media": ["media"], "object": ["object"],
    "subdocument": ["sub_frame"], "frame": ["sub_frame"],
    "xmlhttprequest": ["xmlhttprequest"], "xhr": ["xmlhttprequest"],
    "websocket": ["websocket"], "ping": ["ping"], "other": ["other"],
    "popup": ["main_frame"],            # an ad page opened in a new tab
    "doc": ["main_frame", "sub_frame"], "document": ["main_frame", "sub_frame"],
    "all": ALL_TYPES,
}


def url_filter(pattern):
    """DNR understands ABP's ||, ^, * and | anchors directly; reject anything else odd."""
    body = pattern[2:]
    if not body or body[0] in "*^|" or "|" in body.rstrip("|") or not body.isascii():
        return None
    return "||" + body


def network_rule(line):
    allow = line.startswith("@@")
    if allow:
        line = line[2:]
    if not line.startswith("||"):
        return None
    pattern, opts = line, ""
    if "$" in line:
        pattern, opts = line.rsplit("$", 1)
    cond, types, whole_page = {}, [], False
    for opt in filter(None, opts.split(",")):
        opt = opt.strip().lower()
        if opt in ("third-party", "3p", "~first-party", "~1p"):
            cond["domainType"] = "thirdParty"
        elif opt in ("~third-party", "~3p", "first-party", "1p"):
            cond["domainType"] = "firstParty"
        elif allow and opt in ("document", "doc"):
            whole_page = True
        elif opt in TYPES:
            types += TYPES[opt]
        elif opt.startswith("domain="):
            yes, no = domains(opt[7:], "|")
            if yes is None:
                return None
            if yes:
                cond["initiatorDomains"] = [d.lstrip("*") for d in yes]
            if no:
                cond["excludedInitiatorDomains"] = [d.lstrip("*") for d in no]
        elif opt in ("important", "match-case"):
            continue
        else:
            return None
    flt = url_filter(pattern)
    if flt is None:
        return None
    cond["urlFilter"] = flt
    if whole_page:
        cond["resourceTypes"] = ["main_frame", "sub_frame"]
        return {"priority": 3, "action": {"type": "allowAllRequests"}, "condition": cond}
    if types:
        cond["resourceTypes"] = sorted(set(types))
    return {"priority": 2 if allow else 1, "action": {"type": "allow" if allow else "block"},
            "condition": cond}


def main():
    out, sources = sys.argv[1], sys.argv[2:]
    os.makedirs(out, exist_ok=True)
    lines, privacy_lines = [], []
    for path in sources:
        target = privacy_lines if path.startswith("privacy:") else lines
        with open(path.removeprefix("privacy:"), encoding="utf-8", errors="ignore") as f:
            target += f.read().splitlines()

    host_blocks, other_rules, allows = [], [], []
    generic, specific, scripts = [], defaultdict(list), defaultdict(list)
    seen = set()
    for raw in lines:
        line = raw.strip()
        if not line or line.startswith(("!", "[")) or not line.isascii() or line in seen:
            continue
        seen.add(line)
        if any(m in line for m in ("#@#", "#?#", "#$#", "#%#", "$$")):
            continue
        if "##+js(" in line and line.endswith(")"):
            site, call = line.split("##+js(", 1)
            keys = site_keys(site) if site else None
            fix = scriptlet(call[:-1])
            if keys and fix:
                for k in keys:
                    scripts[k].append(fix)
            continue
        if "##" in line:
            site, sel = line.split("##", 1)
            if not good_selector(sel):
                continue
            if not site:
                generic.append(sel)
            else:
                for k in site_keys(site) or []:
                    specific[k].append(sel)
            continue
        rule = network_rule(line)
        if not rule:
            continue
        if rule["action"]["type"] != "block":
            allows.append(rule)
        elif rule["condition"]["urlFilter"].rstrip("^")[2:].count("/") == 0 and len(rule["condition"]) == 1:
            host_blocks.append(rule)   # plain "||adserver.com^": the most valuable kind
        else:
            other_rules.append(rule)

    privacy, known = [], {json.dumps(r["condition"], sort_keys=True) for r in host_blocks + other_rules}
    for raw in privacy_lines:
        line = raw.strip()
        if not line.isascii() or line.startswith("!"):
            continue
        rule = network_rule(line)
        if not rule:
            continue
        if rule["action"]["type"] != "block":
            allows.append(rule)   # exceptions apply across rulesets, so they live in the core
        elif json.dumps(rule["condition"], sort_keys=True) not in known:
            known.add(json.dumps(rule["condition"], sort_keys=True))
            privacy.append(rule)

    # Exceptions stay with the core so they always apply; plain ad-server blocks next.
    ordered = allows + host_blocks + other_rules
    core, extra = ordered[:CORE_LIMIT], ordered[CORE_LIMIT:]
    for name, rules in (("rules_core.json", core), ("rules_extra.json", extra),
                        ("rules_privacy.json", privacy)):
        for i, r in enumerate(rules, 1):
            r["id"] = i
        with open(os.path.join(out, name), "w", encoding="utf-8") as f:
            json.dump(rules, f, separators=(",", ":"))

    # One rule per selector: a single bad selector in a list would void the whole rule.
    with open(os.path.join(out, "generic.css"), "w", encoding="utf-8") as f:
        f.write("\n".join(f"{s}{{display:none!important}}" for s in dict.fromkeys(generic)))
    with open(os.path.join(out, "cosmetic.json"), "w", encoding="utf-8") as f:
        json.dump({d: list(dict.fromkeys(s)) for d, s in specific.items()},
                  f, separators=(",", ":"), ensure_ascii=True)
    with open(os.path.join(out, "scriptlets.json"), "w", encoding="utf-8") as f:
        json.dump({d: [list(x) for x in dict.fromkeys(map(tuple, s))] for d, s in scripts.items()},
                  f, separators=(",", ":"), ensure_ascii=True)

    print(f"core {len(core)} (allow {len(allows)}, hosts {len(host_blocks)}), extra {len(extra)}, "
          f"privacy {len(privacy)}, "
          f"generic {len(generic)}, sites {len(specific)}, "
          f"fixes {sum(map(len, scripts.values()))} on {len(scripts)} sites")
    if len(core) < 1000:
        sys.exit("too few rules, the lists probably failed to download")


if __name__ == "__main__":
    main()
