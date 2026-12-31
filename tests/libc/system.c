#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <semaphore.h>
#include <signal.h>
#include <setjmp.h>
#include <unistd.h>
#include <errno.h>
#include <sys/wait.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <dirent.h>
#include <fcntl.h>
#include <threads.h>
#include <stdatomic.h>
#include <spawn.h>
#include <time.h>
#include <sys/uio.h>
#include <ftw.h>
#include <malloc.h>
extern char**environ;
static pthread_mutex_t mu=PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t cv=PTHREAD_COND_INITIALIZER;
static long total;
static int ready;
static __thread int tl=5;
static atomic_int at;
static pthread_key_t key;
static pthread_once_t on=PTHREAD_ONCE_INIT;
static int once;
static void o1(void) {
    once++;
}
static void kd(void*p) {
    atomic_fetch_add(&at,1000);
}
static void*th(void*a) {
    pthread_once(&on,o1);
    pthread_setspecific(key,a);
    tl+=(long)a;
    for(int i=0;i<20000;i++) {
        pthread_mutex_lock(&mu);
        total++;
        pthread_mutex_unlock(&mu);
        atomic_fetch_add(&at,1);
    }
    return (void*)(long)tl;
}
static void*waiter(void*a) {
    pthread_mutex_lock(&mu);
    while(!ready) pthread_cond_wait(&cv,&mu);
    pthread_mutex_unlock(&mu);
    return "woke";
}
static void cl(void*p) {
    printf("cleanup %s\n",(char*)p);
}
static void*canc(void*a) {
    pthread_cleanup_push(cl,"c");
    for(;;) pause();
    pthread_cleanup_pop(0);
    return 0;
}
static volatile sig_atomic_t got;
static void sh(int s,siginfo_t*i,void*c) {
    got=s*100+(i->si_pid==getpid());
}
static jmp_buf jb;
static sigjmp_buf sj;
static void segv(int s) {
    siglongjmp(sj,s);
}
static void ex(void) {
    puts("atexit");
}
static int nf;
static int visit(const char*p,const struct stat*s,int f,struct FTW*w) {
    nf++;
    return 0;
}
static int mt(void*a) {
    return 9;
}
int main(int argc,char**argv,char**envp) {
    if(argc>1) {
        printf("child %s %s\n",argv[1],getenv("XV"));
        return 7;
    }
    pthread_key_create(&key,kd);
    pthread_t t[6];
    long sum=0;
    for(long i=0;i<6;i++) if(pthread_create(&t[i],0,th,(void*)(i+1))) puts("create");
    for(int i=0;i<6;i++) {
        void*r;
        pthread_join(t[i],&r);
        sum+=(long)r;
    }
    printf("%ld %ld %d %d %d\n",total,sum,(int)at,once,tl);
    pthread_create(&t[0],0,waiter,0);
    usleep(1000);
    pthread_mutex_lock(&mu);
    ready=1;
    pthread_cond_broadcast(&cv);
    pthread_mutex_unlock(&mu);
    void*r;
    pthread_join(t[0],&r);
    puts(r);
    pthread_create(&t[0],0,canc,0);
    usleep(2000);
    pthread_cancel(t[0]);
    pthread_join(t[0],&r);
    printf("%d\n",r==PTHREAD_CANCELED);
    thrd_t tt;
    int tr;
    thrd_create(&tt,mt,0);
    thrd_join(tt,&tr);
    printf("%d\n",tr);
    sem_t sm;
    sem_init(&sm,0,1);
    sem_wait(&sm);
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME,&ts);
    ts.tv_nsec=0;
    {
        int sr=sem_timedwait(&sm,&ts);
        printf("%d %d\n",sr,errno==ETIMEDOUT);
    }
    pthread_rwlock_t rw=PTHREAD_RWLOCK_INITIALIZER;
    pthread_rwlock_rdlock(&rw);
    printf("%d\n",pthread_rwlock_trywrlock(&rw)==EBUSY);
    pthread_rwlock_unlock(&rw);
    struct sigaction sa={.sa_sigaction=sh,.sa_flags=SA_SIGINFO};
    sigaction(SIGUSR1,&sa,0);
    raise(SIGUSR1);
    printf("%d\n",got);
    int j=setjmp(jb);
    if(j<3) longjmp(jb,j+1);
    printf("%d\n",j);
    signal(SIGSEGV,segv);
    if((j=sigsetjmp(sj,1))==0) *(volatile int*)8=1;
    printf("segv %d\n",j);
    signal(SIGSEGV,SIG_DFL);
    int p[2];
    pipe(p);
    fflush(stdout);
    pid_t pid=fork();
    if(!pid) {
        write(p[1],"from child",10);
        _exit(42);
    }
    int st;
    waitpid(pid,&st,0);
    char b[256];
    int n=read(p[0],b,99);
    b[n]=0;
    printf("%s %d\n",b,WEXITSTATUS(st));
    setenv("XV","env",1);
    fflush(stdout);
    char*av[]={argv[0],"spawned",0};
    posix_spawn(&pid,"/proc/self/exe",0,0,av,environ);
    waitpid(pid,&st,0);
    printf("%d\n",WEXITSTATUS(st));
    FILE*f=popen("echo popen; exit 3","r");
    fgets(b,99,f);
    printf("%s%d\n",b,WEXITSTATUS(pclose(f)));
    fflush(stdout);
    printf("%d\n",WEXITSTATUS(system("exit 5")));
    char tmp[]="/tmp/mxXXXXXX";
    puts(mkdtemp(tmp)?"dir":"no");
    chdir(tmp);
    for(int i=0;i<30;i++) {
        sprintf(b,"f%d",i);
        close(open(b,O_CREAT|O_RDWR,0600));
    }
    DIR*d=opendir(".");
    int c=0;
    struct dirent*de;
    while((de=readdir(d))) c++;
    closedir(d);
    printf("%d\n",c);
    nftw(".",visit,5,0);
    printf("%d\n",nf);
    struct dirent**nl;
    n=scandir(".",&nl,0,alphasort);
    printf("%d %s %s\n",n,nl[2]->d_name,nl[31]->d_name);
    int fd=open("f1",O_RDWR);
    ftruncate(fd,8192);
    char*m=mmap(0,8192,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
    strcpy(m+4096,"mapped");
    munmap(m,8192);
    pread(fd,b,7,4096);
    puts(b);
    struct stat sb;
    fstat(fd,&sb);
    printf("%ld %o\n",(long)sb.st_size,sb.st_mode&0777);
    puts(realpath("f1",b)&&strstr(b,"/f1")?"rp":"no");
    for(int i=0;i<30;i++) {
        sprintf(b,"f%d",i);
        unlink(b);
    }
    chdir("/");
    printf("%d\n",rmdir(tmp));
    int sv[2];
    socketpair(AF_UNIX,SOCK_STREAM,0,sv);
    struct iovec io[2]={{"ab",2},{"cd",2}};
    struct msghdr mh={.msg_iov=io,.msg_iovlen=2};
    printf("%zd ",sendmsg(sv[0],&mh,0));
    n=recv(sv[1],b,9,0);
    b[n]=0;
    puts(b);
    struct pollfd pf={sv[1],POLLIN};
    printf("%d\n",poll(&pf,1,0));
    struct in6_addr a6;
    printf("%d ",inet_pton(AF_INET6,"fe80::1:2",&a6));
    puts(inet_ntop(AF_INET6,&a6,b,99));
    struct in_addr a4;
    inet_aton("10.1.2.3",&a4);
    puts(inet_ntoa(a4));
    printf("%x %x\n",htonl(1),ntohs(0x1234));
    struct addrinfo*ai,hi={.ai_flags=AI_NUMERICHOST,.ai_socktype=SOCK_STREAM};
    printf("%d ",getaddrinfo("127.0.0.1","80",&hi,&ai));
    getnameinfo(ai->ai_addr,ai->ai_addrlen,b,99,b+100,9,NI_NUMERICHOST|NI_NUMERICSERV);
    printf("%s %s\n",b,b+100);
    unsigned h=1;
    void*q[300]={0};
    size_t sz[300];
    for(int i=0;i<60000;i++) {
        h=h*1103515245+12345;
        int k=(h>>16)%300;
        if(q[k]) {
            unsigned char*z=q[k];
            if(z[0]!=(k&255)||z[sz[k]-1]!=(k&255)) {
                puts("HEAP");
                break;
            }
            if(h&0x100) {
                free(q[k]);
                q[k]=0;
            }  else {
                size_t ns=1+(h>>8)%5000;
                q[k]=realloc(q[k],ns);
                sz[k]=ns;
                memset(q[k],k,ns);
            }
        }  else {
            sz[k]=1+(h>>9)%((h&0xf000)?500:200000);
            q[k]=(h&0x80)?malloc(sz[k]):calloc(1,sz[k]);
            memset(q[k],k,sz[k]);
        }
    }
    puts("heap ok");
    void*al=0;
    printf("%d %d\n",posix_memalign(&al,4096,100),(int)((unsigned long)al&4095));
    printf("%d\n",malloc(-1UL/2)==0);
    atexit(ex);
    struct timespec sl={0,1000};
    printf("%d %ld\n",nanosleep(&sl,0),sysconf(_SC_PAGESIZE));
    return 11;
}
