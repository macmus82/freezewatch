# Pairs the begin and complete lines of Stage Manager switches, across log slices.
# In:  compact `log show` lines    Vars: open (unfinished switches from earlier slices), out (same, for the next one), now
# Out: "ms 658" for a switch, "short 120" for a cancelled one (under 300 ms), "unfinished" when no end came in 10 min
# There is no upper limit: a switch that took 20 seconds is the one you want to know about.
{ t=$2; split($1,d,"-"); split(t,h,":"); at=ep(d[1],d[2],d[3],h[1],h[2],h[3]) }
/stageTransition/ && /did begin/ { b[$6]=at; next }
/stageTransition/ && ($6 in b) { ms=int((at-b[$6])*1000+0.5); delete b[$6]
  if(ms<0 || ms>3500000) next                            # the clock changed
  print (ms>=300 ? "ms " : "short ") ms }
BEGIN{ while((getline l < open)>0){ split(l,f," "); b[f[1]]=f[2] } }
END{ split(now,q,/[- :]/); t=ep(q[1],q[2],q[3],q[4],q[5],q[6]); printf "" > out
  for(i in b){ if(t-b[i]>600) print "unfinished"; else printf "%s %.3f\n", i, b[i] > out } }
