// node orders.mjs in.sdfz out.json : every player order with its units (selection for COMMAND, explicit ids for AICOMMAND(S))
import { DemoParser } from "sdfz-demo-parser";
import fs from "fs";
const p = new DemoParser({ skipPackets: false });
const sel = {}; const out = [];
const fl = o => o ? ((o.SHIFT_KEY?'s':'')+(o.CONTROL_KEY?'c':'')+(o.ALT_KEY?'a':'')+(o.META_KEY?'m':'')+(o.RIGHT_MOUSE_KEY?'r':'')+(o.INTERNAL_ORDER?'i':'')) : '';
p.onPacket.add(pk => {
  const d = pk.data, f = Math.round((pk.actualGameTime||0)*30);
  if (pk.name === 'SELECT') sel[d.playerNum] = d.selectedUnitIds;
  else if (pk.name === 'COMMAND') { const c=d.command; out.push([f,d.playerNum,'C',c.cmdName??c.cmdId,c.params,fl(c.options),sel[d.playerNum]||[]]); }
  else if (pk.name === 'AICOMMAND') { const c=d.command; out.push([f,d.playerNum,'A',c.cmdName??c.cmdId,c.params,fl(c.options),[c.unitId]]); }
  else if (pk.name === 'AICOMMANDS') {
    if (d.pairwise) for (const c of d.commands) out.push([f,d.playerNum,'P',c.cmdName??c.cmdId??d.refCmdId,c.params,fl(c.options),[c.unitId]]);
    else for (const c of d.commands) out.push([f,d.playerNum,'M',c.cmdName??c.cmdId??d.refCmdId,c.params,fl(c.options),d.unitIds]);
  } else if (pk.name === 'MAPDRAW') out.push([f,d.playerNum,'D',d.type??'draw',[d.x,d.z],'',[], d.label||'']);
});
const demo = await p.parseDemo(process.argv[2]);
const players = demo.info.players.map(x=>({pn:x.playerId??x.id,name:x.name,team:x.teamId}));
fs.writeFileSync(process.argv[3], JSON.stringify({players, meta:demo.info.meta, orders:out}));
