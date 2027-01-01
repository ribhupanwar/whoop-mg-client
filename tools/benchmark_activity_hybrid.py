"""Local-only fixed hybrid and training-selected comparator for MHEALTH/DSADS."""
import argparse
import json
from pathlib import Path
from whoop.accuracy.activity_hybrid import evaluate, select_weight
from tools.benchmark_activity_directional import load


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('dataset',choices=('mhealth','dsads'))
    p.add_argument('root',type=Path)
    a = p.parse_args()
    split = ((2,3,4,5),(6,7),(8,9,10)) if a.dataset=='mhealth' else ((1,2,3,4),(5,6),(7,8))
    train,cal,test = [list(load(a.root,a.dataset,s)) for s in split]
    weight,scores = select_weight(train)
    print(json.dumps(dict(dataset=a.dataset,selected_weight=weight,training_scores=scores,
                          magnitude=evaluate(train,cal,test,0.),directional=evaluate(train,cal,test,1.),
                          fixed_hybrid=evaluate(train,cal,test,.5),selected=evaluate(train,cal,test,weight)),indent=2))


if __name__=='__main__': main()
