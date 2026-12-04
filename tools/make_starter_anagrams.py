#!/usr/bin/env python3
"""ONE-OFF: writes content/anagrams.json with 40 starter anagrams (there was no anagram content before).
The scrambles are generated with a fixed seed so the result is reproducible. Review the hints before relying on them."""
import json, random, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent
TERMS = [
("AORTA","Largest artery in the body"),("FEMUR","Longest bone of the human body"),
("HEPARIN","Anticoagulant that activates antithrombin"),("ASPIRIN","Irreversible COX inhibitor used as an antiplatelet drug"),
("INSULIN","Hormone secreted by the beta cells of the pancreas"),("DIGOXIN","Cardiac glycoside that inhibits the Na+/K+ ATPase"),
("WARFARIN","Vitamin K antagonist anticoagulant"),("MALARIA","Disease caused by Plasmodium species"),
("CHOLERA","Rice-water stools caused by Vibrio cholerae"),("TYPHOID","Enteric fever caused by Salmonella Typhi"),
("PENICILLIN","First antibiotic, discovered by Fleming"),("THALAMUS","Relay station for sensory pathways in the brain"),
("CEREBELLUM","Part of the brain that coordinates balance and movement"),("DUODENUM","First part of the small intestine"),
("SPLEEN","Largest lymphoid organ"),("PANCREAS","Gland with both endocrine and exocrine functions"),
("HEMOGLOBIN","Oxygen-carrying protein of red blood cells"),("TRACHEA","The windpipe"),
("ESOPHAGUS","Muscular tube from the pharynx to the stomach"),("PERICARDIUM","Double-layered sac surrounding the heart"),
("ALBUMIN","Most abundant plasma protein"),("THYROXINE","Thyroid hormone also known as T4"),
("ADRENALINE","Hormone released by the adrenal medulla in fight or flight"),("GLUCAGON","Pancreatic hormone that raises blood glucose"),
("MORPHINE","Prototype opioid agonist obtained from opium"),("ATROPINE","Muscarinic antagonist used in organophosphate poisoning"),
("NEOSTIGMINE","Cholinesterase inhibitor used in myasthenia gravis"),("METFORMIN","First-line oral drug for type 2 diabetes"),
("FUROSEMIDE","Loop diuretic"),("CIPROFLOXACIN","Fluoroquinolone antibiotic"),
("TETANUS","Lockjaw caused by Clostridium tetani"),("RABIES","Fatal viral encephalitis transmitted by animal bite"),
("DENGUE","Mosquito-borne viral fever with break-bone pain"),("LEPROSY","Chronic disease caused by Mycobacterium leprae"),
("ANAEMIA","Reduced haemoglobin in the blood"),("DIABETES","Metabolic disorder with chronically raised blood glucose"),
("ASTHMA","Reversible airway obstruction with wheeze"),("PLATELET","Cell fragment essential for primary haemostasis"),
("NEPHRON","Functional unit of the kidney"),("COCHLEA","Spiral organ of hearing in the inner ear"),
]
def scramble(word, rng):
    letters = list(word)
    for _ in range(100):
        rng.shuffle(letters)
        if "".join(letters) != word:
            return "".join(letters)
    sys.exit(f"could not scramble {word}")
def main():
    out = ROOT / "content" / "anagrams.json"
    if out.exists():
        sys.exit("content/anagrams.json already exists - refusing to overwrite")
    rng = random.Random(20260101)
    items = [{"id": f"an-{i+1:04d}", "answer": w, "scrambled": scramble(w, rng), "hint": h, "status": "published"}
             for i, (w, h) in enumerate(TERMS)]
    lines = ['{', '  "schema_version": 1,', '  "anagrams": [']
    lines.append(",\n".join("    " + json.dumps(i, ensure_ascii=False) for i in items))
    lines += ['  ]', '}', '']
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote {len(items)} anagrams")
main()
