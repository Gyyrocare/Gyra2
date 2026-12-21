"""Offline consistency checks. No external files or hardware required."""
from pathlib import Path
import re
from decimal import Decimal

root = Path(__file__).resolve().parents[2]
source = (root / "Gyra/Wheel/WheelModels.swift").read_text(encoding="utf-8")
doc = (root / "docs/BATTERY_PROFILES.md").read_text(encoding="utf-8")
reference = [line.rsplit(",", 1) for line in Path(__file__).with_name("gotway_voltages.csv").read_text(encoding="utf-8").splitlines()]
assert len(reference) == 95, "incomplete reference table"
entries = re.findall(r'\.init\(brand: \.(\w+), model: "([^"]+)", series: (\d+), wh: (\d+|nil)\)', source)
section = source.split("private static let additionalSeries:")[1].split("static let catalog:")[0]
entries += [("gotway", model, n, "nil") for model, n in re.findall(r'\("([^"]+)", (\d+)\)', section)]
table = {}
for brand, model, series, wh in entries:
    key = brand, re.sub(r"[ _()-]", "", model.upper())
    assert key not in table, f"ambiguous name: {model}"
    voltage = Decimal(series) * Decimal("4.2")
    table[key] = (voltage, wh)
    cell = "—" if wh == "nil" else wh
    assert f"| {brand} | {model} | {series}S | {voltage:.1f} | {cell} |" in doc, model
for name, v in reference:
    key = "gotway", re.sub(r"[ _()-]", "", name.upper())
    value, wh = table[key]
    assert value == Decimal(v), name
    assert value / Decimal("67.2") in map(Decimal, ("0.625", "1", "1.25", "1.5", "2", "2.25", "2.5", "3.125", "3.75")), name
assert table["inmotion", "V8"] == (Decimal(84), "480")
assert table["inmotion", "P6"] == (Decimal("235.2"), "4200")
assert table["inmotion", "V12S"][0] != table["inmotion", "V12"][0]
assert table["kingsong", "F22P"][0] != table["kingsong", "F22"][0]
assert ("gotway", "XWAY") not in table
assert ("gotway", "MONSTER") not in table
assert len(table) == 152
print(f"OK {len(table)} profiles, {len(reference)} Gotway references, {sum(w != 'nil' for _,w in table.values())} nominal capacities")
