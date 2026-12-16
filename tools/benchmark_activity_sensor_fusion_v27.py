"""Aggregate-only offline V27 capture and optional qualified-context replay."""
import argparse
import json
from whoop.accuracy.activity_sensor_fusion_v27 import Summary, capture_report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("capture")
    p.add_argument("--qualified-summary-jsonl")
    p.add_argument("--source")
    p.add_argument("--clock")
    a=p.parse_args()
    if bool(a.qualified_summary_jsonl)!=bool(a.source and a.clock):
        p.error("summary file, explicit source and clock are required together")
    summaries=[]
    if a.qualified_summary_jsonl:
        # Only use an independently qualified export. This reader does not
        # authenticate the source or validate the clock mapping itself.
        with open(a.qualified_summary_jsonl,encoding="utf-8") as f:
            for line in f:
                if line.strip():
                    if len(summaries)>=2_000_000:
                        raise ValueError("summary replay bound")
                    summaries.append(Summary(**json.loads(line)))
    with open(a.capture,encoding="utf-8") as f:
        result=capture_report((json.loads(line) for line in f if line.strip()),
                              a.source,a.clock,summaries)
    print(json.dumps(result,indent=2))


if __name__=="__main__":
    main()
