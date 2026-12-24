ObjC.import('CoreGraphics');
ObjC.import('Foundation');
function run(argv){
  // Timing only the WindowServer calls (not osascript start-up) = true WindowServer response time.
  var t0 = Date.now();
  var all = ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionAll, 0));
  var on = ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements, 0));
  var cg = Date.now() - t0;
  function tally(arr){ var c={}; for (var i=0;i<arr.count;i++){ var w=arr.objectAtIndex(i); var o=ObjC.unwrap(w.objectForKey('kCGWindowOwnerName'))||'?'; c[o]=(c[o]||0)+1;} return c; }
  var a=tally(all), o=tally(on);
  var keys=Object.keys(a).sort(function(x,y){return a[y]-a[x];});
  var mode = (argv && argv[0]) || 'report';
  if (mode === 'onscreen') { var app=argv[1]||''; return String(o[app]||0); }
  if (mode === 'compact') {
    return 'total='+all.count+' onscreen='+on.count+' cg_ms='+cg+' top=['+keys.slice(0,8).map(function(k){return k.replace(/ /g,'_')+':'+a[k];}).join(' ')+']';
  }
  var out=['TOTAL windows='+all.count+' onscreen='+on.count+' (WindowServer answered in '+cg+' ms)', 'all\tonscr\tapp'];
  for (var i=0;i<Math.min(25,keys.length);i++){ out.push(a[keys[i]]+'\t'+(o[keys[i]]||0)+'\t'+keys[i]); }
  return out.join('\n');
}
