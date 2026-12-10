import json, sys, collections
d = json.load(open(sys.argv[1]))
E = d["events"]
print("  conjunctions", len(E), dict(collections.Counter(e["response_status"] for e in E)),
      "escalated misses", sorted(round(e["miss_distance_m"]) for e in E if e["response_status"] == "escalated"))
tcas = sorted(e["tca_ns"] / 3.6e12 for e in E if e.get("tca_ns"))
print("  passes between %.3f and %.3f h" % (tcas[0], tcas[-1]))
t = d["train"]
print("  closest any two:", t["min_m"], "m")
for x in sorted(t["pairs"], key=lambda x: x["min_m"])[:4]:
    ph = {k.split("-")[-1] if "km" in k else "main": ("burning " if v["burning"] else "") + ",".join(f"{o[-3:]}:{s}" for o, s in sorted(v["phase"].items()))
          for k, v in x["phase"].items()}
    print("   %5d m at %.3f h  %s" % (x["min_m"], x["at_sim_ns"] / 3.6e12, ph))
