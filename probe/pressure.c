#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <unistd.h>
#include <string.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <libproc.h>
#include <sys/sysctl.h>
#include <time.h>

typedef struct {int pid; char name[96]; long long cpu; int rss,ins,threads;} row;
static row prev[16384], all[16384];
static int cmpcpu(const void *a,const void *b){const row *x=a,*y=b;return (y->cpu>x->cpu)-(y->cpu<x->cpu);}
static int cmpmem(const void *a,const void *b){const row *x=a,*y=b;return y->rss-x->rss;}
static int cmpin(const void *a,const void *b){const row *x=a,*y=b;return y->ins-x->ins;}
static double now(void){struct timespec ts;clock_gettime(CLOCK_MONOTONIC,&ts);return ts.tv_sec+ts.tv_nsec*1e-9;}
int main(int argc,char **argv){
  setbuf(stdout,NULL);
  mach_timebase_info_data_t tb; mach_timebase_info(&tb);
  int pids[16384], nprev=0, sample=0;
  double base=now(), last=base;
  host_cpu_load_info_data_t lastcpu={0};
  vm_statistics64_data_t lastvm={0};
  uint64_t mem=0; size_t ml=sizeof(mem);sysctlbyname("hw.memsize",&mem,&ml,NULL,0);
  printf("[host] cores=%ld ramMiB=%llu pid=%d\n",sysconf(_SC_NPROCESSORS_ONLN),mem>>20,getpid());
  while(1) {
    double stamp=now(),delta=stamp-last;
    vm_statistics64_data_t v={0};host_cpu_load_info_data_t c={0};
    mach_msg_type_number_t vs=HOST_VM_INFO64_COUNT,cs=HOST_CPU_LOAD_INFO_COUNT;
    if(host_statistics64(mach_host_self(),HOST_VM_INFO64,(host_info64_t)&v,&vs)||host_statistics(mach_host_self(),HOST_CPU_LOAD_INFO,(host_info_t)&c,&cs))return 2;
    int pressure=0;size_t l=sizeof(pressure); sysctlbyname("kern.memorystatus_vm_pressure_level",&pressure,&l,NULL,0);
    unsigned int ticks[CPU_STATE_MAX], total=0;
    for(int i=0;i<CPU_STATE_MAX;++i){ticks[i]=c.cpu_ticks[i]-lastcpu.cpu_ticks[i];total+=ticks[i];}
    double load[3]={0};getloadavg(load,3);double mib=vm_page_size/1048576.;
    printf("[sample] t=%.1f dt=%.1f load=%.2f user=%.1f sys=%.1f idle=%.1f pressure=%d free=%.0f wired=%.0f compressed=%.0f files=%.0f internal=%.0f pageinMiB=%.1f swapoutMiB=%.1f decompressedMiB=%.1f\n",
      stamp-base,delta,load[0],ticks[0]*100./(total+1),ticks[1]*100./(total+1),ticks[2]*100./(total+1),pressure,v.free_count*mib,v.wire_count*mib,v.compressor_page_count*mib,v.external_page_count*mib,v.internal_page_count*mib,
      (v.pageins-lastvm.pageins)*mib,(v.swapouts-lastvm.swapouts)*mib,(v.decompressions-lastvm.decompressions)*mib);
    int n=0, p=proc_listallpids(pids,sizeof(pids)),threads=0;
    for(int i=0;i<p&&i<16384;i++){
      struct proc_taskinfo task;
      if(pids[i]<=0||proc_pidinfo(pids[i],PROC_PIDTASKINFO,0,&task,sizeof(task))!=sizeof(task))continue;
      row *r=&all[n++];r->pid=pids[i];r->cpu=task.pti_total_user+task.pti_total_system;r->rss=(int)(task.pti_resident_size/1048576);r->ins=task.pti_pageins;r->threads=task.pti_threadnum;threads+=r->threads;
      r->name[0]=0;proc_name(pids[i],r->name,sizeof(r->name));for(char *k=r->name;*k;k++)if(*k<32||*k==':'||*k=='#')*k='_';
    }
    row diffs[16384];
    memcpy(diffs,all,sizeof(row)*n);
    for(int i=0;i<n;i++)for(int j=0;j<nprev;j++)if(diffs[i].pid==prev[j].pid){diffs[i].cpu-=prev[j].cpu;diffs[i].ins-=prev[j].ins;break;}
    printf("[tasks] t=%.1f count=%d threads=%d scan=%.2f\n",stamp-base,n,threads,now()-stamp);
    for(int s=0;s<3;s++){
      qsort(diffs,n,sizeof(row),s==0?cmpcpu:s==1?cmpmem:cmpin);
      printf("[top-%s]",s==0?"cpu":s==1?"mem":"in");
      for(int i=0;i<9&&i<n;i++){
        row *r=&diffs[i];printf(" %s(%d)=%0.1f%%/%dM/%din",r->name,r->pid,r->cpu*((double)tb.numer/tb.denom)/1e7/(delta>0.1?delta:1),r->rss,r->ins);
      }
      puts("");
    }
    memcpy(prev,all,sizeof(row)*n);nprev=n;last=stamp;lastvm=v;lastcpu=c;
    if(argc>1&&++sample>=atoi(argv[1]))break;
    sleep(15);
  }
}
