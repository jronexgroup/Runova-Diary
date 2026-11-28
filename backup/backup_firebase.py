import os
import json
import requests
from datetime import datetime

PROJECT_ID = "runova-diary"
API_KEY = "AIzaSyDKPSsRup2SgN04pfx7_Ae0PqkCR7z34ro"
BASE_URL = f"https://firestore.googleapis.com/v1/projects/{PROJECT_ID}/databases/(default)/documents"

def _fetch_all(url):
    """GET a Firestore list endpoint, following pagination (pageSize=300)."""
    docs = []
    token = None
    while True:
        u = f"{url}&pageSize=300" if token is None else f"{url}&pageSize=300&pageToken={token}"
        resp = requests.get(u)
        if resp.status_code != 200:
            print(f"Error fetching {url}: {resp.status_code} - {resp.text}")
            break
        data = resp.json()
        docs.extend(data.get("documents", []))
        token = data.get("nextPageToken")
        if not token:
            break
    return docs

def backup_firestore(backup_dir="backups"):
    os.makedirs(backup_dir, exist_ok=True)
    
    backup_data = {
        "backup_info": {
            "project_id": PROJECT_ID,
            "created_at": datetime.now().isoformat(),
            "version": "1.1"
        },
        "users": {}
    }
    
    users_url = f"{BASE_URL}/users?key={API_KEY}"
    user_docs = _fetch_all(users_url)
    if not user_docs:
        print("No users found")
        return None
    
    for user_doc in user_docs:
        user_id = user_doc["name"].split("/")[-1]
        user_fields = _parse_fields(user_doc.get("fields", {}))
        
        backup_data["users"][user_id] = {
            "user": user_fields,
            "transactions": [],
            "daily_balances": [],
            "settings": {}
        }
        
        txns_url = f"{BASE_URL}/users/{user_id}/transactions?key={API_KEY}&orderBy=createdAt%20desc"
        for txn_doc in _fetch_all(txns_url):
            txn_id = txn_doc["name"].split("/")[-1]
            txn_fields = _parse_fields(txn_doc.get("fields", {}))
            backup_data["users"][user_id]["transactions"].append({
                "id": txn_id,
                **txn_fields
            })
        
        balances_url = f"{BASE_URL}/users/{user_id}/daily_balances?key={API_KEY}&orderBy=dateKey%20desc"
        for bal_doc in _fetch_all(balances_url):
            bal_id = bal_doc["name"].split("/")[-1]
            bal_fields = _parse_fields(bal_doc.get("fields", {}))
            backup_data["users"][user_id]["daily_balances"].append({
                "id": bal_id,
                **bal_fields
            })
        
        # Back up every settings document (accounts, commissions, ai_settings,
        # ledger, and anything added later) instead of a hardcoded list.
        settings_url = f"{BASE_URL}/users/{user_id}/settings?key={API_KEY}"
        for settings_doc in _fetch_all(settings_url):
            key = settings_doc["name"].split("/")[-1]
            backup_data["users"][user_id]["settings"][key] = _parse_fields(
                settings_doc.get("fields", {})
            )
    
    timestamp = datetime.now().strftime("%Y-%m-%d_%H-%M-%S")
    filename = f"backup_{timestamp}.json"
    filepath = os.path.join(backup_dir, filename)
    
    with open(filepath, "w") as f:
        json.dump(backup_data, f, indent=2)
    
    print(f"Backup created: {filepath}")
    return filepath

def _parse_fields(fields):
    result = {}
    for key, value in fields.items():
        result[key] = _parse_value(value)
    return result

def _parse_value(value):
    if "stringValue" in value:
        return value["stringValue"]
    if "integerValue" in value:
        return int(value["integerValue"])
    if "doubleValue" in value:
        return float(value["doubleValue"])
    if "booleanValue" in value:
        return value["booleanValue"]
    if "nullValue" in value:
        return None
    if "arrayValue" in value:
        return [_parse_value(v) for v in value["arrayValue"].get("values", [])]
    if "mapValue" in value:
        return _parse_fields(value["mapValue"].get("fields", {}))
    if "timestampValue" in value:
        return value["timestampValue"]
    if "geoPointValue" in value:
        return value["geoPointValue"]
    if "referenceValue" in value:
        return value["referenceValue"]
    return str(value)

if __name__ == "__main__":
    backup_firestore()
