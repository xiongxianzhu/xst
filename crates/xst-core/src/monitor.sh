# Read-only sampler run on a dedicated SSH channel. No profile values enter this script.
export LC_ALL=C
os=$(uname -s)
case "$os" in
Linux)
    version=$(awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release)
    model=$(awk -F': ' '/^model name|^Hardware/{print $2;exit}' /proc/cpuinfo)
    cores=$(grep -c '^cpu[0-9]' /proc/stat)
    delay=3
    ;;
Darwin)
    version="macOS $(sw_vers -productVersion)"
    model=$(sysctl -n machdep.cpu.brand_string)
    cores=$(sysctl -n hw.logicalcpu)
    boot=$(sysctl -n kern.boottime | awk '{print $4+0}')
    delay=2
    ;;
*) echo xst-unsupported; exit 1 ;;
esac
name=$(uname -n)
arch=$(uname -m)
while :; do
    printf 'xst-start\t%s\t%s\t%s\t%s\t%s\n' "$name" "${version:-$os}" "$arch" "$cores" "$model" || exit
    if [ "$os" = Linux ]; then
        # Only CPU-specific hwmon drivers and thermal zones, in millidegrees Celsius.
        for sensor in /sys/class/hwmon/hwmon* /sys/class/thermal/thermal_zone*; do
            if [ -r "$sensor/name" ]; then
                read -r label < "$sensor/name"
                case "$label" in
                    coretemp|k10temp|zenpower|cpu_thermal|cpu-thermal)
                        for input in "$sensor"/temp*_input; do
                            if [ -r "$input" ]; then read -r t < "$input" && echo "$t"; fi
                        done ;;
                esac
            elif [ -r "$sensor/type" ] && [ -r "$sensor/temp" ]; then
                read -r label < "$sensor/type"
                case "$label" in x86_pkg_temp|cpu-thermal|cpu_thermal|cpu[0-9]-thermal) read -r t < "$sensor/temp" && echo "$t";; esac
            fi
        done | awk '$1>0 && $1<=150000 && $1>m {m=$1} END{if(m)print "temp",m/1000}'
        awk '/^cpu /{for(i=2;i<=9;i++) t+=$i;printf "ticks %.0f %.0f\n",t,$5+$6;exit}' /proc/stat
        awk '{print "up",int($1)}' /proc/uptime
        awk '{print "load",$1,$2,$3}' /proc/loadavg
        awk '{v[$1]=$2}END{a=v["MemAvailable:"];if(!a)a=v["MemFree:"]+v["Buffers:"]+v["Cached:"];
            printf "mem %.0f %.0f %.0f %.0f\n",v["MemTotal:"]*1024,a*1024,v["SwapTotal:"]*1024,v["SwapFree:"]*1024}' /proc/meminfo
        awk 'NR>2 && $1!="lo:"{r+=$2;w+=$10}END{printf "net %.0f %.0f\n",r,w}' /proc/net/dev
        awk '$3 ~ /^(sd[a-z]+|vd[a-z]+|xvd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+)$/ {r+=$6;w+=$10;n++}
            END{if(n)printf "io %.0f %.0f\n",r*512,w*512}' /proc/diskstats
        if command -v ip >/dev/null; then
            ip -o -4 addr show scope global | awk '{split($4,a,"/"); print "addr",$2,a[1]}'
        else
            hostname -I | awk '{if($1)print "addr -",$1}'
        fi
    else
        if command -v osx-cpu-temp >/dev/null; then
            osx-cpu-temp | awk '$1+0>0{print "temp",$1+0;exit}'
        fi
        iostat -c 2 -w 1 -n 0 | awk 'END{print "cpu",100-$3;print "load",$4,$5,$6}'
        echo "up $(($(date +%s) - boot))"
        free=$(vm_stat | awk 'NR==1{p=$8}/Pages (free|inactive|speculative):/{n+=$3}END{printf "%.0f",p*n}')
        sysctl -n vm.swapusage | awk -v mem="$(sysctl -n hw.memsize)" -v free="$free" '{printf "mem %s %s %.0f %.0f\n",mem,free,$3*1048576,$9*1048576}'
        netstat -ibn | awk '$1!="lo0" && $3~/^<Link/ {r+=$(NF-4);w+=$(NF-1)}
            $1!="lo0" && $4~/^[0-9]+\./{print "addr",$1,$4}END{printf "net %.0f %.0f\n",r,w}'
    fi
    df -klP | awk 'NR>1 && ($6=="/" || ($1~/^\/dev\// && $6!~/^\/System\/Volumes\//)){
        printf "disk %.0f %.0f ",$2*1024,$4*1024;for(i=6;i<=NF;i++)printf "%s%s",$i,(i==NF?"\n":" ")}'
    echo xst-end || exit
    sleep "$delay"
done
