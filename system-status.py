#!/usr/bin/env python3
"""Read-only, unprivileged Linux status and APT history. No dependencies."""
import argparse
import datetime as dt
import glob
import json
import unicodedata
import gzip
import os
import re
import shutil
import socket
import subprocess
import sys
from pathlib import Path


def run(*args):
    try:
        return subprocess.check_output(args, text=True, stderr=subprocess.DEVNULL, timeout=2).strip()
    except (OSError, subprocess.SubprocessError):
        return ''


def read(path):
    try:
        return Path(path).read_text().strip()
    except OSError:
        return ''


def parse_date(value):
    try:
        return dt.datetime.strptime(' '.join(value.split()), '%Y-%m-%d %H:%M:%S')
    except ValueError:
        return None


def count_packages(value):
    # APT separates package entries with commas outside version parentheses.
    return len(re.findall(r'(?:^|,)\s*[^,\s()]+\s*\(', value))


def apt_records():
    records, unreadable = [], 0
    files = glob.glob('/var/log/apt/history.log*')
    for file in files:
        try:
            opener = gzip.open if file.endswith('.gz') else open
            with opener(file, 'rt', encoding='utf-8', errors='replace') as f:
                content = f.read()
        except (OSError, EOFError):
            unreadable += 1
            continue
        for block in re.split(r'\n(?=Start-Date:)', content):
            fields = dict(re.findall(r'^([\w-]+):[ \t]*([^\n]*)', block, re.M))
            start = parse_date(fields.get('Start-Date', ''))
            if start is None:
                continue
            end = parse_date(fields.get('End-Date', ''))
            records.append(dict(start=start, end=end, ok=bool(end and 'Error' not in fields),
                upgraded=count_packages(fields.get('Upgrade', '')), installed=count_packages(fields.get('Install', '')),
                removed=count_packages(fields.get('Remove', ''))+count_packages(fields.get('Purge', '')),
                command=fields.get('Commandline','unknown'), error=fields.get('Error','')))
    return sorted(records,key=lambda x:x['start'],reverse=True), bool(files), unreadable


def demo_records():
    now=dt.datetime.now()
    today=now.replace(hour=1,minute=17,second=0,microsecond=0)
    if today>now: today-=dt.timedelta(days=1)
    return [dict(start=today-dt.timedelta(days=d,minutes=5), end=today-dt.timedelta(days=d), ok=True,
                 upgraded=n, installed=i, removed=r, command='/usr/bin/unattended-upgrade',error='')
            for d,n,i,r in [(0,12,1,0),(2,5,0,0),(5,18,0,1),(12,7,0,0),(19,9,2,0)]]


def stamp(value):
    return value.strftime('%Y-%m-%d %H:%M') if value else 'Unknown'


def apt_history(records, present, unreadable, limit):
    print('APT TRANSACTION HISTORY (local time)')
    print('UPG = upgraded, ADD = installed, DEL = removed/purged')
    if not present or unreadable:
        print('Note: APT history missing or some logs unreadable; results may be incomplete.')
    if not records:
        print('No readable APT transactions found.'); return
    print(f'{"START":16}  {"END":16}  {"UPG":>5} {"ADD":>5} {"DEL":>5}  {"RESULT":10}  COMMAND')
    for r in records[:limit]:
        result='OK' if r['ok'] else ('ERROR' if r['error'] else 'INCOMPLETE')
        print(f'{stamp(r["start"]):16}  {stamp(r["end"]):16}  {r["upgraded"]:5} {r["installed"]:5} {r["removed"]:5}  {result:10}  {r["command"]}')


def timer(unit):
    state=run('systemctl','is-active',unit)
    if not state:
        # check_output raises on inactive, so query ActiveState directly.
        state=run('systemctl','show','-p','ActiveState','--value',unit)
    if state != 'active': return state.upper() if state else 'Unknown'
    value=run('systemctl','show','-p','NextElapseUSecRealtime','--value',unit)
    return value or 'Not scheduled'


# Display helpers. Keep ANSI escape sequences out of width calculations.
ANSI = re.compile(r'\x1b\[[0-9;]*m')


def cells(s):
    return sum(0 if unicodedata.combining(c) else 2 if unicodedata.east_asian_width(c) in 'WF' else 1 for c in ANSI.sub('', s))


def clean(s):
    return ''.join(c if c.isprintable() else ' ' for c in ANSI.sub('', str(s)))


def clip(s, n):
    s = clean(s)
    if cells(s) <= n:
        return s
    if n <= 3:
        return '.' * max(0, n)
    out = ''
    for ch in s:
        if cells(out + ch) > n - 3:
            break
        out += ch
    return out + '...'


def pad(s, n):
    return s + ' ' * max(0, n - cells(s))


def gib(n):
    return f'{n / 1024**3:.1f}'


def service_state(unit):
    load = run('systemctl', 'show', '-p', 'LoadState', '--value', unit)
    if load == 'not-found':
        return 'NOT INSTALLED'
    return (run('systemctl', 'show', '-p', 'ActiveState', '--value', unit) or 'UNKNOWN').upper()


def interface_addresses():
    raw = run('ip', '-j', 'address', 'show', 'up')
    if not raw:
        return [('Addresses', run('hostname', '-I') or 'Unknown')], 0
    try:
        interfaces = json.loads(raw)
    except ValueError:
        return [('Addresses', run('hostname', '-I') or 'Unknown')], 0
    result, virtual = [], 0
    for iface in interfaces:
        name = iface.get('ifname', '')
        if name == 'lo':
            continue
        if re.match(r'^(docker\d*|br-[0-9a-f]+|veth.*|virbr\d*|cni\d*|flannel.*)$', name):
            virtual += 1
            continue
        ips = [a['local'] for a in iface.get('addr_info', []) if a.get('scope') == 'global' and a.get('local')]
        if ips:
            result.append((name, ', '.join(ips)))
    return result or [('Addresses', 'No global addresses found')], virtual


def timer_details(unit, window, now):
    value = timer(unit)
    if service_state(unit)=='NOT INSTALLED':
        return 'Not installed', 'NOT SCHEDULED', 'muted'
    # systemd prints e.g. Wed 2026-12-09 01:10:00 EST, in host local time.
    match = re.search(r'(\d{4}-\d{2}-\d{2})\s+(\d{2}):(\d{2}):(\d{2})', value)
    if not match:
        return value, 'NOT SCHEDULED' if value.lower() in ('unknown', 'not scheduled', 'n/a') else value.upper(), 'muted'
    try:
        scheduled = dt.datetime.fromisoformat(match.group(1) + 'T' + ':'.join(match.groups()[1:]))
    except ValueError:
        return value, 'UNKNOWN', 'muted'
    hour = scheduled.hour + scheduled.minute / 60 + scheduled.second / 3600
    start, end = window
    inside = start <= hour < end if start < end else hour >= start or hour < end
    return value, 'IN WINDOW' if inside else 'OUTSIDE TARGET', 'good' if inside else 'warn'


def dashboard(demo, records, present, unreadable, width, color, ascii_mode=False):
    now = dt.datetime.now()
    palette = {'cyan':'38;5;81', 'purple':'38;5;141', 'blue':'38;5;75', 'green':'38;5;79', 'amber':'38;5;221', 'pink':'38;5;211', 'muted':'38;5;245', 'text':'38;5;252', 'good':'38;5;84', 'warn':'38;5;220', 'bad':'38;5;203'}
    def paint(s, tone='text', bold=False):
        return ('\033[' + ('1;' if bold else '') + palette[tone] + 'm' + s + '\033[0m') if color else s
    if ascii_mode:
        tl=tr=bl=br='+'; hz='-'; vt='|'; solid='#'; empty='.'
    else:
        tl,tr,bl,br,hz,vt,solid,empty='╭╮╰╯─│━╌'
    if demo:
        host='APPS-01'; osname='Ubuntu 24.04.5 LTS'; kernel='6.8.0-151-generic'; uptime='1 day, 15 hours, 22 minutes'; boot=(now-dt.timedelta(days=1,hours=15,minutes=22)).strftime('%Y-%m-%d %H:%M:%S')
        addresses=[('ens18','192.168.20.40')]; virtual=6; load='0.14 / 0.17 / 0.14'; cpus='8'; mem='2.3 / 7.8 GiB'; mp=30; disk='43.6 / 96.9 GiB'; dp=47; swap='0.0 / 4.0 GiB'; sp=0; inode=19
        sync='YES'; failed='0'; docker='ACTIVE'; aptstate='ACTIVE'; reboot='NO'; auto='INACTIVE'; pkgs=''; version='Standalone / unmanaged'
        def next_demo(hour, minute, second):
            candidate=now.replace(hour=hour,minute=minute,second=second,microsecond=0)
            if candidate<=now: candidate+=dt.timedelta(days=1)
            return candidate.strftime('%Y-%m-%d %H:%M:%S')
        timers=[(next_demo(1,10,0),'OUTSIDE TARGET','warn'),(next_demo(6,17,46),'OUTSIDE TARGET','warn'),('INACTIVE','NOT SCHEDULED','muted')]
    else:
        host=socket.gethostname().split('.')[0].upper(); osname='Linux'
        for line in read('/etc/os-release').splitlines():
            if line.startswith('PRETTY_NAME='): osname=line.split('=',1)[1].strip('"'); break
        kernel=os.uname().release; uptime=re.sub(r'^up ', '', run('uptime','-p') or 'Unknown'); boot=run('uptime','-s') or 'Unknown'
        addresses,virtual=interface_addresses(); load=' / '.join(read('/proc/loadavg').split()[:3]) or 'Unknown'; cpus=str(os.cpu_count() or '?')
        m={k:int(v)*1024 for k,v in re.findall(r'^(\w+):\s+(\d+) kB',read('/proc/meminfo'),re.M)}
        total=m.get('MemTotal',0); used=max(0,total-m.get('MemAvailable',total)); mp=100*used/total if total else None; mem=f'{gib(used)} / {gib(total)} GiB' if total else 'Unknown'
        st=m.get('SwapTotal',0); su=st-m.get('SwapFree',st); sp=100*su/st if st else None; swap=f'{gib(su)} / {gib(st)} GiB' if st else 'Not configured'
        d=shutil.disk_usage('/'); disk=f'{gib(d.used)} / {gib(d.total)} GiB'; dp=100*d.used/(d.used+d.free) if d.used+d.free else None
        try:
            v=os.statvfs('/'); inode=100*(v.f_files-v.f_ffree)/v.f_files if v.f_files else None
        except OSError: inode=None
        sync=run('timedatectl','show','-p','NTPSynchronized','--value').upper() or 'UNKNOWN'; failed=run('systemctl','show','-p','NFailedUnits','--value') or 'UNKNOWN'
        reboot='YES' if Path('/run/reboot-required').exists() else 'NO'; pkgs=', '.join(read('/run/reboot-required.pkgs').splitlines()) or 'Not recorded'
        auto='HELD' if Path('/etc/dotfiles/no-auto-reboot').exists() else ('ENABLED' if service_state('dotfiles-reboot.timer')=='ACTIVE' else service_state('dotfiles-reboot.timer'))
        aptstate='ACTIVE' if all(service_state(u)=='ACTIVE' for u in ['apt-daily.timer','apt-daily-upgrade.timer']) else 'CHECK / UNKNOWN'
        timers=[timer_details(u,w,now) for u,w in zip(['apt-daily.timer','apt-daily-upgrade.timer','dotfiles-reboot.timer'],[(22,24),(0,2),(2,5)])]
        version=read('/etc/dotfiles/version') or 'Standalone / unmanaged'; docker=service_state('docker.service')
    successful=[r for r in records if r['ok']]
    upgrades=[r for r in successful if r['upgraded']]
    last=upgrades[0] if upgrades else None; latest=records[0] if records else None
    def totals(days):
        recent=[r for r in successful if r['end'] and r['end']>=now-dt.timedelta(days=days)]
        return (f'{sum(r["upgraded"] for r in recent)} packages / {len(recent)} tx' if present and (records or not unreadable) else 'Unknown')
    def kv(label, value, n, tone='text'):
        lw=min(19,max(11,n//3)); value=clip(value,max(1,n-lw-1))
        return paint(pad(clip(label,lw),lw),'muted')+' '+paint(value,tone)
    def meter(label, value, percent, n):
        tone='muted' if percent is None else 'bad' if percent>=90 else 'warn' if percent>=75 else 'good'
        num='N/A' if percent is None else f'{percent:.0f}%'
        left=clip(label,n-7)
        inline = cells(left)+cells(value)+len(num)+4 <= n
        start=paint(left,'text',True) + ('  '+paint(value,'muted') if inline else '')
        title=start+' '*max(1,n-cells(start)-len(num))+paint(num,tone,True)
        size=max(1,n); filled=0 if percent is None else round(size*max(0,min(100,percent))/100)
        # A subdued blue-to-green ramp on the healthy portion, warning colors above 75%.
        if color and tone=='good':
            shades=[39,45,44,43,42,48,84]
            active=''.join(f'\033[38;5;{shades[min(6,i*7//max(1,size))]}m{solid}' for i in range(filled))+'\033[0m'
        else: active=paint(solid*filled,tone)
        return [title,active+paint(empty*(size-filled),'muted')]+([] if inline else [paint(clip(value,n),'muted')])
    def panel(title, tone, n, body):
        inner=n-4; tag=' '+title+' '; top=paint(tl+hz,tone)+paint(clip(tag,n-3),tone,True)+paint(hz*max(0,n-3-cells(clip(tag,n-3)))+tr,tone)
        return top,[paint(vt,tone)+' '+pad(row,inner)+' '+paint(vt,tone) for row in body],paint(bl+hz*(n-2)+br,tone),tone
    def row_panels(specs):
        gap=2; usable=width-gap*(len(specs)-1); sizes=[usable//len(specs)]*len(specs)
        sizes[-1]+=usable-sum(sizes)
        panels=[panel(title,tone,n,builder(n-4)) for (title,tone,builder),n in zip(specs,sizes)]
        print((' '*gap).join(p[0] for p in panels))
        for i in range(max(len(p[1]) for p in panels)):
            print((' '*gap).join(p[1][i] if i<len(p[1]) else paint(vt,p[3])+' '*(n-2)+paint(vt,p[3]) for p,n in zip(panels,sizes)))
        print((' '*gap).join(p[2] for p in panels))
    def system(n):
        r=[kv(k,v,n) for k,v in [('OS',osname),('Kernel',kernel),('Uptime',uptime),('Last reboot',boot),('CPU threads',cpus),('Load 1/5/15m',load)]]
        r.append(''); r.append(paint('NETWORK INTERFACES','cyan',True))
        for k,v in addresses[:4]: r.append(kv(k,v,n))
        if len(addresses)>4: r.append(paint(f'+ {len(addresses)-4} more interfaces (ip addr)','muted'))
        if virtual: r.append(paint(clip(f'{virtual} virtual interfaces hidden',n),'muted'))
        return r
    def resources(n):
        r=[]
        for i,(label,value,pct) in enumerate([('Memory',mem,mp),('Root filesystem',disk,dp),('Swap',swap,sp),('Root inodes','Filesystem inode utilization',inode)]):
            if i:r.append('')
            r.extend(meter(label,value,pct,n))
        return r
    def health(n):
        def tone(v,good): return 'good' if v in good else 'muted' if v in ('NOT INSTALLED','UNKNOWN') else 'warn'
        return [kv('Time sync',sync,n,tone(sync,('YES',))),kv('Failed units',failed,n,'good' if failed=='0' else 'bad' if failed.isdigit() else 'warn'),kv('Docker',docker,n,tone(docker,('ACTIVE',))),kv('APT timers',aptstate,n,tone(aptstate,('ACTIVE',))),kv('Reboot required',reboot,n,'good' if reboot=='NO' else 'warn'),kv('Auto reboot',auto,n,tone(auto,('ENABLED',))), '',paint(clip('Reboot pending' if reboot=='YES' else 'No reboot required',n),'warn' if reboot=='YES' else 'good',True)]+([paint(clip(pkgs,n),'muted')] if reboot=='YES' else [])
    def history(n):
        recent=[r for r in records if not r['ok'] and r['start']>=now-dt.timedelta(days=7)]
        result='OK' if latest and latest['ok'] else 'ERROR / INCOMPLETE' if latest else 'UNKNOWN'
        rows=[kv('Last upgrade',stamp(last['end']) if last else 'Not recorded',n),kv('Packages upgraded',str(last['upgraded']) if last else 'Unknown',n,'good' if last else 'muted'),kv('Last APT activity',stamp((latest['end'] or latest['start'])) if latest else 'Not recorded',n),kv('Last result',result,n,'good' if result=='OK' else 'warn'),kv('Past 7 days',totals(7),n),kv('Past 30 days',totals(30),n),kv('7-day issues',str(len(recent)) if present and not unreadable else 'Unknown',n,'warn' if recent else 'muted'),'',paint(clip('Coverage: retained readable APT logs'+(' (partial)' if unreadable else '') if present else 'APT logs not found',n),'muted')]
        return rows
    def schedule(n):
        rows=[]
        for i,(label,window,(value,status,tone)) in enumerate(zip(['Download updates','Install updates','Reboot check'],['22:00-00:00','00:00-02:00','02:00-05:00'],timers)):
            if i: rows.append('')
            if n>=54:
                tag='['+status+']'; left=clip(label+'  '+window,n-len(tag)-1)
                rows.append(paint(pad(left,n-len(tag)-1),'text',True)+' '+paint(tag,tone))
                rows.append(paint('Next: ','muted')+paint(clip(value,n-6),tone))
            else:
                rows.extend([paint(clip(label+'  '+window,n),'text',True),paint(clip(value,n),tone),paint(clip(status,n),tone)])
        if any(t[1]=='OUTSIDE TARGET' for t in timers):
            rows.extend(['',paint(clip('Warning: active timer differs from target window.',n),'warn')])
        return rows
    print()
    title=f'{host} - | SYSTEM STATUS'; date=now.strftime('%a %Y-%m-%d %H:%M:%S')
    print(paint(clip(title,width),'cyan',True))
    print(paint(clip(date+'  |  '+version+('  |  DEMO DATA' if demo else ''),width),'muted'))
    print(paint(hz*width,'cyan'))
    top=[('01 / SYSTEM + NETWORK','cyan',system),('02 / RESOURCES','green',resources),('03 / HEALTH + SERVICES','purple',health)]
    bottom=[('04 / UPDATE HISTORY','blue',history),('05 / MAINTENANCE  (local time)','amber',schedule)]
    if width>=150: row_panels(top); row_panels(bottom)
    elif width>=100: row_panels(top[:2]); row_panels([top[2],bottom[0]]); row_panels([bottom[1]])
    else:
        for spec in top+bottom: row_panels([spec])
    if unreadable: print(paint(clip('Some APT logs could not be read; totals may be incomplete.',width),'warn'))
    print(paint(clip('dothelp  |  apt-history  |  hfind TEXT  |  maintenance  |  dotupdate',width),'muted'))
    print()


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--demo',action='store_true',help='Use simulated data; no system probes')
    p.add_argument('--width',type=int,default=None,help='Override terminal width')
    p.add_argument('--no-color',action='store_true')
    p.add_argument('--ascii',action='store_true',help='Use ASCII borders and meters')
    p.add_argument('--color',action='store_true',help='Force ANSI colors even when piped')
    p.add_argument('--apt-history',type=int,nargs='?',const=20,metavar='N',help='Show N recent APT transactions')
    args=p.parse_args()
    records,present,unreadable=(demo_records(),True,0) if args.demo else apt_records()
    if args.apt_history is not None:
        if args.apt_history<1: p.error('N must be positive')
        apt_history(records,present,unreadable,args.apt_history); return
    width=max(40,args.width or shutil.get_terminal_size((100,24)).columns)
    dashboard(args.demo,records,present,unreadable,width,(args.color or sys.stdout.isatty()) and not args.no_color and not os.getenv('NO_COLOR') and os.getenv('TERM')!='dumb', args.ascii)

if __name__=='__main__': main()
