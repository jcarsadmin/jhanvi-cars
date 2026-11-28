#!/usr/bin/env python3
"""Work out what Jenkins should build and deploy.

Usage: ci/plan.py BASE_REF MODE OUT_FILE
  BASE_REF  git ref to diff against (last release tag, PR target), or "" to build everything
  MODE      "changed" or "all"
  OUT_FILE  JSON plan written here (read by the Jenkinsfile with readJSON)

The service table matches .github/workflows/ci-cd.yml.
"""
import json
import subprocess
import sys

# name | build context | Helm image key | Helm migration key
SERVICES = [
    ("api-gateway",          "backend/api-gateway",          "apiGateway",          None),
    ("auth-service",         "backend/auth-service",         "authService",         "auth"),
    ("user-service",         "backend/user-service",         "userService",         "user"),
    ("driver-service",       "backend/driver-service",       "driverService",       "driver"),
    ("booking-service",      "backend/booking-service",      "bookingService",      "booking"),
    ("vehicle-service",      "backend/vehicle-service",      "vehicleService",      "vehicle"),
    ("payment-service",      "backend/payment-service",      "paymentService",      "payment"),
    ("notification-service", "backend/notification-service", "notificationService", "notification"),
    ("frontend",             "frontend",                     "frontend",            None),
]


def changed_files(base):
    # Files touched by commits in base..HEAD, ignoring the release commits Jenkins
    # (or GitHub Actions) pushes itself ("deploy: ... [skip ci]"), so a bumped tag in
    # values.yaml is not mistaken for a chart change.
    out = subprocess.run(
        ["git", "log", "--format=", "--name-only",
         "--invert-grep", "--fixed-strings", "--grep=[skip ci]",
         f"{base}..HEAD"],
        check=True, capture_output=True, text=True,
    ).stdout
    return sorted({line for line in out.splitlines() if line})


def main():
    base, mode, out_file = sys.argv[1:4]

    if mode == "all" or not base:
        files = None  # everything
    else:
        files = changed_files(base)

    def touched(prefix):
        return files is None or any(f.startswith(prefix + "/") for f in files)

    services = [
        {
            "name": name,
            "context": ctx,
            "valuesKey": key,
            "migrationKey": mig or "",
        }
        for name, ctx, key, mig in SERVICES
        if touched(ctx)
    ]
    chart_changed = touched("helm/jhanvi-cars")

    plan = {
        "base": base or "(none)",
        "services": services,
        "chartChanged": chart_changed,
        "deploy": bool(services) or chart_changed,
    }
    with open(out_file, "w") as f:
        json.dump(plan, f, indent=2)

    print(f"Diff base: {plan['base']}")
    print("Services:", [s["name"] for s in services] or "none")
    print("Chart changed:", chart_changed)


if __name__ == "__main__":
    main()
