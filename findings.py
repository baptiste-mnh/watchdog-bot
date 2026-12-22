"""Display of the CVE findings, shared by alert.sh and checks/16-critical-open.sh.

The state keeps one finding per CVE and package. A source package is often split
in several binary ones (chromium, chromium-common, chromium-driver), so the same
CVE would be listed once for each: they are merged here, for display only.
"""
import re

# "<dot> <b>names</b> · CVE in <code>package</code> <fix note>"
LINE = re.compile(r"^(\S+ <b>.*?</b>) · (\S+) in <code>(.*?)</code> (.*)$")


def group(lines):
    """One line per container, set of packages and fix, with all its CVEs."""
    packages, out = {}, []
    for line in lines:
        m = LINE.match(line)
        if not m:
            out.append(line)
            continue
        where, cve, pkg, note = m.groups()
        packages.setdefault((where, cve, note), set()).add(pkg)
    cves = {}
    for (where, cve, note), pkgs in packages.items():
        cves.setdefault((where, tuple(sorted(pkgs)), note), set()).add(cve)
    for (where, pkgs, note), ids in cves.items():
        out.append("%s · %s in %s %s" % (
            where, ", ".join(sorted(ids)), ", ".join("<code>%s</code>" % p for p in pkgs), note))
    # Those without a fix at the end
    return sorted(out, key=lambda l: ("(no fix yet)" in l, l))


def count(lines):
    """Number of CVEs, each counted once per container whatever its packages."""
    return len({m.group(1, 2) if (m := LINE.match(l)) else l for l in lines})
