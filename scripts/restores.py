#!/usr/bin/env python3
"""Regenerate src/Data/Restores.lua from the game's own data, retail and Forever.

The keybinds in src/Core/Priority.lua need to know which consumables heal, which
restore mana, and which are plain food or plain drink - and which of them are
conjured, and how they rank. Nothing a client API returns says any of that: the
class and subclass put water, buff food and a fish feast in the same bucket, and
put healing, mana and combat potions in another. The client's spell data does
say it, so the answer is read from there, here, ahead of time.

What it writes, per item, is one number: the item's base level times 64, plus
these flags:

     1  heals: a potion or Healthstone whose use heals outright
     2  restores mana: a potion or gem whose use gives mana outright
     4  food: eating restores health over time
     8  drink: drinking restores mana over time
    16  conjured: the game's own conjured flag. Healthstones and mage food and
        water carry it, and so do retail's Fleeting potions, which expire
    32  potion: filed under Potion, which is what tells a Fleeting potion from
        a Healthstone

Food and drink count only when the restore sits on the item's own spell. Buff
food reaches its restore through a triggered spell, so it is left out by the
same rule, and a key meant for water never eats a raid feast.

Anything usable in one zone or in battlegrounds only (Forever's zone potions,
the battleground draughts) is left out: a key that picks it everywhere else does
nothing.

Run it again after a patch that adds potions, food or drink, and commit the
result. An item it has not seen yet is never picked wrongly, only not at all.

    python3 scripts/restores.py                        # newest builds
    python3 scripts/restores.py --wow 12.1.7.71319 --wowf 1.60.1.71309
    python3 scripts/restores.py --cache /tmp/db2        # reuse downloaded CSVs

Standard library only. The tables come from wago.tools, which publishes each
client build's DB2 tables as CSV: "wow" is retail, "wowf" is WoW Forever.
"""

import argparse
import csv
import io
import json
import pathlib
import sys
import urllib.request

WAGO = "https://wago.tools"
PRODUCTS = ("wow", "wowf")

# Its default Python user agent is refused with a 403.
USER_AGENT = "PeaversConsumableBar-datagen"

OUTPUT = pathlib.Path(__file__).resolve().parent.parent / "src" / "Data" / "Restores.lua"

HEALS, MANA, FOOD, DRINK, CONJURED, POTION = 1, 2, 4, 8, 16, 32
FLAG_BITS = 64

# ItemEffect.TriggerType for "Use:".
TRIGGER_ON_USE = 0

CLASS_CONSUMABLE = 0
SUBCLASS_POTION = 1
SUBCLASS_FOOD = 5
SUBCLASS_OTHER = 8  # Healthstones, mana gems

# ItemSparse.Flags_0
ITEM_FLAG_CONJURED = 0x2

# SpellEffect.Effect
EFFECT_APPLY_AURA = 6
EFFECT_HEAL = 10
EFFECT_ENERGIZE = 30
EFFECT_HEAL_PCT = 136
EFFECT_ENERGIZE_PCT = 137

# SpellEffect.EffectAura. Retail's food and drink use the first of each pair,
# WoW Forever's (and older retail rows) the second.
HEALTH_OVER_TIME = {20, 84}
POWER_OVER_TIME = {21, 85}

POWER_MANA = 0

# SpellMisc.Attributes_3: SPELL_ATTR3_ONLY_BATTLEGROUNDS.
ATTR3_ONLY_BATTLEGROUNDS = 0x800


def fetch(url):
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request, timeout=300) as response:
        return response.read().decode("utf-8")


def newest_build(product):
    builds = json.loads(fetch(f"{WAGO}/api/builds")).get(product) or []
    if not builds:
        sys.exit(f"wago.tools lists no builds for {product}")
    return max(builds, key=lambda build: build.get("created_at", ""))["version"]


def table(product, name, build, cache):
    if cache:
        path = cache / f"{product}_{name}.csv"
        if path.exists():
            return list(csv.DictReader(io.StringIO(path.read_text(encoding="utf-8"))))
    text = fetch(f"{WAGO}/db2/{name}/csv?build={build}")
    if cache:
        cache.mkdir(parents=True, exist_ok=True)
        (cache / f"{product}_{name}.csv").write_text(text, encoding="utf-8")
    return list(csv.DictReader(io.StringIO(text)))


def flags_for(subclass, effects):
    """The restore flags one on-use spell earns an item of this subclass."""
    flags = 0
    for effect, aura, misc in effects:
        if subclass in (SUBCLASS_POTION, SUBCLASS_OTHER):
            if effect in (EFFECT_HEAL, EFFECT_HEAL_PCT):
                flags |= HEALS
            if effect in (EFFECT_ENERGIZE, EFFECT_ENERGIZE_PCT) and misc == POWER_MANA:
                flags |= MANA
        elif subclass == SUBCLASS_FOOD and effect == EFFECT_APPLY_AURA:
            if aura in HEALTH_OVER_TIME:
                flags |= FOOD
            if aura in POWER_OVER_TIME and misc == POWER_MANA:
                flags |= DRINK
    return flags


def collect(product, build, cache):
    def rows(name):
        return table(product, name, build, cache)

    items = {
        int(row["ID"]): int(row["SubclassID"])
        for row in rows("Item")
        if int(row["ClassID"]) == CLASS_CONSUMABLE
    }

    sparse = {}
    for row in rows("ItemSparse"):
        item_id = int(row["ID"])
        if item_id in items and row["Display_lang"].strip():
            sparse[item_id] = (
                row["Display_lang"].strip(),
                int(row["ItemLevel"]),
                int(row["Flags_0"]) & ITEM_FLAG_CONJURED != 0,
            )

    effects = {int(row["ID"]): row for row in rows("ItemEffect")}
    on_use = {}
    for row in rows("ItemXItemEffect"):
        item_id = int(row["ItemID"])
        effect = effects.get(int(row["ItemEffectID"]))
        if item_id in sparse and effect and int(effect["TriggerType"]) == TRIGGER_ON_USE:
            on_use.setdefault(item_id, set()).add(int(effect["SpellID"]))

    wanted = {spell for spells in on_use.values() for spell in spells}

    spell_effects = {}
    for row in rows("SpellEffect"):
        spell = int(row["SpellID"])
        if spell in wanted:
            spell_effects.setdefault(spell, []).append(
                (int(row["Effect"]), int(row["EffectAura"]), int(row["EffectMiscValue_0"])))

    zone_locked = {
        int(row["SpellID"])
        for row in rows("SpellCastingRequirements")
        if int(row["SpellID"]) in wanted and int(row["RequiredAreasID"]) > 0
    }
    zone_locked |= {
        int(row["SpellID"])
        for row in rows("SpellMisc")
        if int(row["SpellID"]) in wanted
        and int(row["Attributes_3"]) & ATTR3_ONLY_BATTLEGROUNDS
    }

    found = {}
    for item_id, spells in on_use.items():
        if spells & zone_locked:
            continue
        flags = 0
        for spell in spells:
            flags |= flags_for(items[item_id], spell_effects.get(spell, ()))
        if not flags:
            continue
        name, level, conjured = sparse[item_id]
        if conjured:
            flags |= CONJURED
        if items[item_id] == SUBCLASS_POTION:
            flags |= POTION
        found[item_id] = (max(level, 0), flags, name)
    return found


FLAG_NAMES = ((HEALS, "heals"), (MANA, "mana"), (FOOD, "food"), (DRINK, "drink"),
              (CONJURED, "conjured"), (POTION, "potion"))


def render_table(found, indent):
    lines = []
    for item_id in sorted(found):
        level, flags, name = found[item_id]
        kinds = ", ".join(label for bit, label in FLAG_NAMES if flags & bit)
        # Names go in a comment, which ends at the line: nothing in one can
        # break out of it, quotes included.
        name = name.replace("\n", " ")
        lines.append(f"{indent}[{item_id}] = {level * FLAG_BITS + flags}, -- {name} ({kinds}, level {level})")
    return lines


def render(builds, found):
    lines = [
        "local _, PCBar = ...",
        "",
        "-- GENERATED by scripts/restores.py. Do not edit by hand: run the script.",
        f"-- Retail {builds['wow']}, WoW Forever {builds['wowf']}.",
        "--",
        "-- Item ID -> base item level * 64 + flags: 1 heals, 2 restores mana,",
        "-- 4 food, 8 drink, 16 conjured, 32 potion. What reads it, and why it is a",
        "-- list at all, is at the top of src/Core/Priority.lua.",
        "--",
        "-- Only the running game's table is built: the other branch is never executed.",
        "",
        "local Commons = _G.PeaversCommons",
        "local isForever = (Commons and Commons.Client and Commons.Client.isForever) == true",
        "",
        "if isForever then",
        "    PCBar.Restores = {",
    ]
    lines += render_table(found["wowf"], "        ")
    lines += [
        "    }",
        "else",
        "    PCBar.Restores = {",
    ]
    lines += render_table(found["wow"], "        ")
    lines += [
        "    }",
        "end",
    ]
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--wow", help="a retail build such as 12.1.7.71319 (default: newest)")
    parser.add_argument("--wowf", help="a Forever build such as 1.60.1.71309 (default: newest)")
    parser.add_argument("--cache", type=pathlib.Path,
                        help="directory to keep downloaded tables in, as <product>_<table>.csv")
    parser.add_argument("--output", type=pathlib.Path, default=OUTPUT)
    args = parser.parse_args()

    builds = {"wow": args.wow or newest_build("wow"), "wowf": args.wowf or newest_build("wowf")}
    found = {}
    for product in PRODUCTS:
        found[product] = collect(product, builds[product], args.cache)
        if not found[product]:
            sys.exit(f"nothing found in {product} {builds[product]}; refusing to write an empty list")
        print(f"{len(found[product])} items from {product} {builds[product]}")

    args.output.write_text(render(builds, found), encoding="utf-8", newline="\n")
    print(f"-> {args.output}")


if __name__ == "__main__":
    main()
