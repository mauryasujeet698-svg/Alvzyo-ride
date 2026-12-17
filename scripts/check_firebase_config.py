"""Offline checks against the Android registrations in Firebase Console."""
import os
import re

PROJECT = "alvzyo-ride"
SENDER = "178250171089"
APPS = {
    "ADMIN": "1:178250171089:android:e62083ff902a4f37dd3bf0",
    "CUSTOMER": "1:178250171089:android:cdfce726b14193bddd3bf0",
    "DRIVER": "1:178250171089:android:d2166a4207911a3add3bf0",
}


def validate(env):
    expected = {"FIREBASE_PROJECT_ID": PROJECT, "FIREBASE_MESSAGING_SENDER_ID": SENDER}
    expected.update({"FIREBASE_APP_ID_" + role: app for role, app in APPS.items()})
    errors = [name for name, value in expected.items() if env.get(name, "").strip() != value]
    if not re.fullmatch(r"AIza[A-Za-z0-9_-]{35}", env.get("FIREBASE_API_KEY", "").strip()):
        errors.append("FIREBASE_API_KEY")
    if errors:
        raise SystemExit("Check Firebase Android configuration: " + ", ".join(errors))


if __name__ == "__main__":
    validate(os.environ)
    print("Firebase Android registrations and key format match. Live access remains untested.")
