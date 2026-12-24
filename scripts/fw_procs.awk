# CPU used by each process since the last run, from cumulative CPU time (exact, not a decaying average).
# In:  ps -axo pid=,time=,rss=,comm=     Vars: ts, boot (epoch), min (label), state (last run), out (this run)
# Out: minute,pid,name,cpu%,memoryMB
function secs(t,  d,a,n,x){ d=0; if(index(t,"-")){split(t,x,"-"); d=x[1]; t=x[2]}
  n=split(t,a,":"); return n==3 ? d*86400+a[1]*3600+a[2]*60+a[3] : d*86400+a[1]*60+a[2] }
BEGIN{ while((getline l < state)>0){ split(l,f," "); if(f[1]=="TS") pts=f[2]; else prev[f[1]]=f[2] }
  if(pts<boot) pts=0 }                                   # process ids from before a restart mean nothing now
{ pid=$1; c=secs($2); rss=$3; $1=$2=$3=""; name=substr($0,4); sub(".*/","",name); gsub(/,/,"_",name)
  print pid, c > out
  if(pts>0 && ts>pts){ d=c-prev[pid]; if(d<0) d=c        # new process, or a reused id: all its CPU time is recent
    pct=d*100/(ts-pts); if(pct>=1) printf "%s,%d,%s,%.1f,%d\n", min, pid, name, pct, rss/1024 } }
END{ print "TS", ts > out }
