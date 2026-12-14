import os
import re
import subprocess
import sys
from pathlib import Path

SCAD_FILE = Path(__file__).parent / "case.scad"


def get_value(content, var_name):
    match = re.search(rf"^{var_name}\s*=\s*([^;]+);", content, re.MULTILINE)
    return match.group(1).strip() if match else None


def set_value(content, var_name, new_val):
    return re.sub(
        rf"^({var_name}\s*=\s*)([^;]+)(;)",
        rf"\g<1>{new_val}\g<3>",
        content,
        count=1,
        flags=re.MULTILINE,
    )


def ask_float(label, current):
    while True:
        raw = input(f"{label} [{current} mm]: ").strip().replace(",", ".")
        if not raw:
            return current
        try:
            return f"{float(raw):g}"
        except ValueError:
            print("Zadej platne cislo (nebo Enter pro ponechani).")


def ask_bool(label, current):
    default_str = "a" if current == "true" else "n"
    while True:
        raw = input(f"{label} (a/n) [{default_str}]: ").strip().lower()
        if not raw:
            return current
        if raw in ("a", "ano", "y", "yes", "true", "1"):
            return "true"
        if raw in ("n", "ne", "no", "false", "0"):
            return "false"
        print("Zadej 'a' nebo 'n'.")


def export_stls(scad_path):
    env = os.environ.copy()
    env["QT_QPA_PLATFORM"] = "offscreen"
    parts = [
        ("all", "case.stl"),
        ("bottom", "bottom.stl"),
        ("top", "top.stl"),
        ("cap", "cap.stl"),
    ]
    for part, filename in parts:
        out_path = scad_path.parent / filename
        print(f"Exportuji {filename}...")
        subprocess.run(
            ["openscad", "-D", f'part="{part}"', "-o", str(out_path), str(scad_path)],
            env=env,
            check=True,
        )
    print("Hotovo, STL soubory jsou vygenerovane.")


def main():
    if not SCAD_FILE.exists():
        print(f"Soubor {SCAD_FILE} nebyl nalezen.")
        sys.exit(1)

    content = SCAD_FILE.read_text(encoding="utf-8")
    print("=== Aktualizace rozmeru pro case.scad ===")
    print("(Pro ponechani puvodni hodnoty stiskni jen Enter)\n")

    fields = [
        ("esp_pcb_h", "Tloustka PCB ESP32-S3-Zero"),
        ("esp_total_h", "Celkova vyska ESP32-S3-Zero vcetne USB-C/soucastek"),
        ("esp_usb_center_h", "Vyska stredu USB-C na ESP32 od spodni strany PCB"),
        ("adapter_w", "Sirka tela DLTech redukce"),
        ("adapter_h", "Tloustka (vyska) tela DLTech redukce"),
        ("adapter_l", "Delka tela DLTech redukce"),
        ("total_internal_l", "Celkova delka (zadni hrana ESP32 po konec tela redukce)"),
        ("usb_plug_l", "Delka trciciho kovoveho USB-C konektoru"),
        ("front_wall", "Predni stena pred USB-C (0 = zarovno pro 6.8mm konektor)"),
        ("cap_tol", "Vule krytky na krcku pouzdra (na jednu stranu)"),
    ]

    for var, label in fields:
        curr = get_value(content, var)
        if curr is not None:
            new_val = ask_float(label, curr)
            content = set_value(content, var, new_val)

    curr_led = get_value(content, "enable_led_hole")
    if curr_led is not None:
        new_led = ask_bool("Chces otvor (svetlovod 1.75mm) pro RGB LED?", curr_led)
        content = set_value(content, "enable_led_hole", new_led)
        if new_led == "true":
            for var, label in [
                ("led_x", "Pozice LED od stredove osy X"),
                ("led_y_from_rear", "Vzdalenost LED od zadni hrany desky ESP32"),
            ]:
                curr = get_value(content, var)
                if curr is not None:
                    content = set_value(content, var, ask_float(label, curr))

    curr_boot = get_value(content, "enable_boot_holes")
    if curr_boot is not None:
        new_boot = ask_bool("Chces dirky pro BOOT a RESET tlacitka?", curr_boot)
        content = set_value(content, "enable_boot_holes", new_boot)

    curr_hs = get_value(content, "use_heatset_inserts")
    if curr_hs is not None:
        new_hs = ask_bool("Pouzivas mosazne zavitove vlozky M2x3 (jinak samorez)?", curr_hs)
        content = set_value(content, "use_heatset_inserts", new_hs)

    curr_cr = get_value(content, "enable_crush_ribs")
    if curr_cr is not None:
        new_cr = ask_bool("Chces deformacni zebra (crush ribs) nad redukci (jinak 0.5mm prostor pro penovou pasku)?", curr_cr)
        content = set_value(content, "enable_crush_ribs", new_cr)

    SCAD_FILE.write_text(content, encoding="utf-8")
    print(f"\nUlozeno do {SCAD_FILE.name}.")

    export_ans = input("\nChces rovnou vygenerovat STL soubory pres OpenSCAD? (a/n) [n]: ").strip().lower()
    if export_ans in ("a", "ano", "y", "yes"):
        export_stls(SCAD_FILE)


if __name__ == "__main__":
    main()
