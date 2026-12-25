"""The table in checks/gate-run.sh: which checks there are, their C-numbers and the group (job) each runs in."""
import re


def gate_table(root):
    """[(C-number, check, group)] in run order."""
    text = (root / "checks" / "gate-run.sh").read_text()
    body = re.search(r'^CHECKS_TABLE="\n(.*?)"$', text, re.M | re.S)
    return [tuple(line.split()) for line in body.group(1).splitlines()] if body else []
