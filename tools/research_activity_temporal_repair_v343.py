"""V343: bounded temporal evidence repair, research only.
Never bridge missing samples, background, or unsupported labels.
A single competing window can be repaired only when its original
probability supports the surrounding class. No cascading repairs.
"""
import unittest

def repair(labels, probabilities, starts, stride, min_support=.25, max_competitor=.45):
    if not (len(labels)==len(probabilities)==len(starts)) or stride<=0:
        raise ValueError("invalid evidence")
    if any(b<=a for a,b in zip(starts,starts[1:])):
        raise ValueError("nonmonotonic starts")
    import math
    if any(not math.isfinite(v) or not 0<=v<=1 for p in probabilities for v in p.values()):
        raise ValueError("invalid probability")
    out=list(labels)
    for i in range(1,len(labels)-1):
        left,mid,right=labels[i-1:i+2]
        if left!=right or left==mid or any(not x or x.startswith("@") for x in (left,mid,right)):
            continue
        if starts[i]-starts[i-1]!=stride or starts[i+1]-starts[i]!=stride:
            continue
        p=probabilities[i]
        if left in p and mid in p and p[left]>=min_support and p[mid]<=max_competitor:
            out[i]=left
    return out

class Tests(unittest.TestCase):
    def test_weak_competitor(self):
        self.assertEqual(repair(["press","raise","press"],[{},{"press":.35,"raise":.4},{}],[0,50,100],50),["press"]*3)
    def test_gap(self):
        self.assertEqual(repair(["press","raise","press"],[{},{"press":.35,"raise":.4},{}],[0,50,150],50),["press","raise","press"])
    def test_background(self):
        self.assertEqual(repair(["press","@background","press"],[{},{"press":.35,"@background":.4},{}],[0,50,100],50),["press","@background","press"])
    def test_strong_competitor(self):
        self.assertEqual(repair(["press","raise","press"],[{},{"press":.3,"raise":.7},{}],[0,50,100],50),["press","raise","press"])

if __name__=="__main__":
    unittest.main()
