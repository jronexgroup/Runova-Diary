"""One-time migration to the account-ledger model.

What it does (writes only, no deletes of transactions):
  1. Creates users/{uid}/settings/ledger with the closing balances of an
     anchor day. Balances after that day are derived from transactions.
  2. Restores the historical Nov 24 archive doc from the pre-fix backup
     (its hardcoded fields were zeroed by the old bug).
  3. Deletes the corrupt Nov 28 archive doc; that date is now derived.

Run with:
    python3 backup/migrate_ledger.py [anchor_backup.json] [anchor_date]

Defaults: the SAFE backup and 2026-11-27.
"""

import json
import sys

import requests

PROJECT_ID = "runova-diary"
API_KEY = "AIzaSyDKPSsRup2SgN04pfx7_Ae0PqkCR7z34ro"
BASE = f"https://firestore.googleapis.com/v1/projects/{PROJECT_ID}/databases/(default)/documents"
UID = "46a73026-e1df-4355-9782-031803ac9445"

DEFAULT_BACKUP = "backups/SAFE/backup_2026-11-28_21-16-37_BEFORE_LEDGER.json"
PRE_FIX_BACKUP = "backups/backup_2026-11-26_13-47-41.json"
ANCHOR_DATE = "2026-11-27"
RESTORE_DATE = "2026-11-24"
DELETE_DATE = "2026-11-28"


def conv(value):
    if isinstance(value, bool):
        return {"booleanValue": value}
    if isinstance(value, (int, float)):
        return {"doubleValue": float(value)}
    if isinstance(value, dict):
        return {"mapValue": {"fields": {k: conv(v) for k, v in value.items()}}}
    if isinstance(value, list):
        return {"arrayValue": {"values": [conv(v) for v in value]}}
    if isinstance(value, str):
        return {"stringValue": value}
    if value is None:
        return {"nullValue": None}
    raise TypeError(type(value))


def load(path):
    return json.load(open(path))["users"][UID]


def main():
    backup_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_BACKUP
    anchor_date = sys.argv[2] if len(sys.argv) > 2 else ANCHOR_DATE

    source = load(backup_path)
    balances = {b["dateKey"]: b for b in source["daily_balances"]}
    if anchor_date not in balances:
        raise SystemExit(f"anchor date {anchor_date} not found in {backup_path}")

    anchor = balances[anchor_date]
    ledger = {
        "anchorDate": anchor_date,
        "balances": {
            "aeps": anchor["aepsClosingBalance"],
            "hasibul": anchor["hasibulClosingBalance"],
            "runaLaila": anchor["runaLailaClosingBalance"],
            **anchor.get("customClosingBalances", {}),
        },
    }

    print(f"Anchor: {anchor_date}")
    for account, amount in sorted(ledger["balances"].items()):
        print(f"  {account[:12]:<14} {amount:>12.2f}")

    url = f"{BASE}/users/{UID}/settings/ledger?key={API_KEY}"
    resp = requests.patch(url, json={"fields": {k: conv(v) for k, v in ledger.items()}})
    print(f"\nledger write: {resp.status_code}")
    if resp.status_code != 200:
        raise SystemExit(resp.text)

    # Restore the historical Nov 24 archive doc.
    pre = {b["dateKey"]: b for b in load(PRE_FIX_BACKUP)["daily_balances"]}
    doc = pre[RESTORE_DATE]
    fields = {k: conv(v) for k, v in doc.items() if k != "id"}
    url = f"{BASE}/users/{UID}/daily_balances/{RESTORE_DATE}?key={API_KEY}"
    resp = requests.patch(url, json={"fields": fields})
    print(f"{RESTORE_DATE} restore: {resp.status_code}")
    if resp.status_code != 200:
        raise SystemExit(resp.text)

    # Today's archive doc is corrupt and unused once the ledger is active.
    url = f"{BASE}/users/{UID}/daily_balances/{DELETE_DATE}?key={API_KEY}"
    resp = requests.delete(url)
    print(f"{DELETE_DATE} archive delete: {resp.status_code}")

    print("\nDone.")


if __name__ == "__main__":
    main()
