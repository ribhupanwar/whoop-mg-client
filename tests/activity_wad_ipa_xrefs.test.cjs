'use strict';
const test=require('node:test');
const assert=require('node:assert/strict');
const {selfTest}=require('../tools/research/wad_ipa_xrefs.cjs');
test('WAD pinned static address reference fixtures',()=>assert.equal(selfTest(),8));
