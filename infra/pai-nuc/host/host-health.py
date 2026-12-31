#!/usr/bin/env python3
"""Print pai's hardware and update health as key=value lines, for the journal.

Run hourly by host-health.timer. Fluent Bit turns the pairs into fields, so New
Relic can chart them and alert on them. A drive that can't be read is reported
with healthy=0 rather than skipped.
"""
import glob
import json
import os
import subprocess
import time

# systemd sets STATE_DIRECTORY from the unit's StateDirectory.
PENDING_SINCE = os.path.join(os.environ.get("STATE_DIRECTORY", "/var/lib/host-health"), "security-updates-pending-since")


def line(**fields):
    print(" ".join(f"{k}={v}" for k, v in fields.items() if v is not None), flush=True)


def drive_fields(report):
    fields = {
        "healthy": int(bool(report.get("smart_status", {}).get("passed"))),
        "temperature_c": report.get("temperature", {}).get("current"),
        "power_on_hours": report.get("power_on_time", {}).get("hours"),
    }
    nvme = report.get("nvme_smart_health_information_log")
    if nvme:
        fields.update(wear_percent=nvme.get("percentage_used"), media_errors=nvme.get("media_errors"),
                      unsafe_shutdowns=nvme.get("unsafe_shutdowns"), spare_percent=nvme.get("available_spare"))
    ata = {a["id"]: a for a in report.get("ata_smart_attributes", {}).get("table", [])}
    if ata:
        def raw(i):
            return ata[i]["raw"]["value"] if i in ata else None

        # 5 reallocated sectors, 187 uncorrectable errors
        errors = [n for n in (raw(5), raw(187)) if n is not None]
        fields.update(media_errors=sum(errors) if errors else None,
                      # 174 on Intel drives; 233 counts down from 100 as it wears
                      unsafe_shutdowns=raw(174),
                      wear_percent=100 - ata[233]["value"] if 233 in ata else None)
    return fields


def pending_days(count):
    """Days since security updates were last at zero. The file's age is the clock."""
    if count == 0:
        if os.path.exists(PENDING_SINCE):
            os.remove(PENDING_SINCE)
        return 0
    if not os.path.exists(PENDING_SINCE):
        open(PENDING_SINCE, "w").close()
    return round((time.time() - os.path.getmtime(PENDING_SINCE)) / 86400, 1)


def main():
    for path in sorted(glob.glob("/sys/block/sd*") + glob.glob("/sys/block/nvme*n*")):
        name = os.path.basename(path)
        out = subprocess.run(["smartctl", "--json", "--health", "--attributes", f"/dev/{name}"],
                             capture_output=True, text=True).stdout
        try:
            fields = drive_fields(json.loads(out))
        except ValueError:
            fields = {"healthy": 0}
        line(check="drive", drive=name, **fields)

    temperature = None
    for zone in glob.glob("/sys/class/thermal/thermal_zone*"):
        if open(zone + "/type").read().strip() == "x86_pkg_temp":
            temperature = int(open(zone + "/temp").read()) // 1000
    fs = os.statvfs("/")
    updates = subprocess.run(["/usr/lib/update-notifier/apt-check"], capture_output=True, text=True).stderr
    security = int(updates.split(";")[1]) if ";" in updates else None
    line(check="host", cpu_temperature_c=temperature,
         disk_used_percent=round(100 - 100 * fs.f_bavail / fs.f_blocks, 1),
         security_updates=security,
         security_updates_days=None if security is None else pending_days(security),
         reboot_required=int(os.path.exists("/var/run/reboot-required")))


if __name__ == "__main__":
    main()
