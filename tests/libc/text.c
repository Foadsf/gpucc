#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include <wctype.h>
#include <wchar.h>
#include <regex.h>
#include <fnmatch.h>
#include <glob.h>
#include <search.h>
#include <time.h>
#include <getopt.h>
#include <libgen.h>
#include <crypt.h>
#include <iconv.h>
#include <locale.h>
#include <stdint.h>
#include <sys/time.h>
#include <monetary.h>
#include <langinfo.h>
static unsigned h=2166136261u;
static void H(const void*p,size_t n) {
    const unsigned char*c=p;
    while(n--) h=(h^*c++)*16777619u;
}
static int cmp(const void*a,const void*b) {
    int x=*(int*)a,y=*(int*)b;
    return (x>y)-(x<y);
}
static int cmpr(const void*a,const void*b,void*c) {
    return *(int*)c*cmp(a,b);
}
static int cs(const void*a,const void*b) {
    return strcmp(a,b);
}
static void walk(const void*n,VISIT v,int d) {
    if(v==postorder||v==leaf) printf("%s@%d ",*(char**)n,d);
}
int main(int argc,char**argv) {
    static unsigned char a[600],b[600];
    srand(5);
    for(int al=0;al<9;al++) for(int bl=0;bl<9;bl++) for(int n=0;n<140;n+=(n<40?1:7)) {
        for(int i=0;i<600;i++) {
            a[i]=i*7+n;
            b[i]=i*3;
        }
        memcpy(a+al,b+bl,n);
        H(a,600);
        memmove(a+20+al,a+20+bl,n);
        H(a,600);
        memset(a+al,n,n);
        H(a,600);
        int m=memcmp(a+al,b+bl,n);
        m=(m>0)-(m<0);
        H(&m,4);
        void*q=memchr(b+bl,21,n);
        int k=q?(unsigned char*)q-b:-1;
        H(&k,4);
    }
    printf("mem %08x\n",h);
    char s[64];
    for(int i=0;i<20;i++) {
        memset(s,'x',63);
        s[i+3]=0;
        int k=strlen(s+3)+strnlen(s,9);
        H(&k,4);
    }
    printf("len %08x\n",h);
    printf("%s %s %d %d %d %d\n",strstr("hello world wide","world"),strrchr("a/b/c",'/'),strcmp("abc","abd")<0,strncmp("abc","abd",2),strcasecmp("HeLLo","hEllO"),(int)strspn("aabbc","ab"));
    printf("%s %d %s\n",strpbrk("hello","xyzl"),(int)strcspn("hello","l"),(char*)memmem("abcdefgh",8,"def",3));
    strcpy(s,"a,b;;c");
    for(char*sv,*t=strtok_r(s,",;",&sv);t;t=strtok_r(0,",;",&sv)) printf("<%s>",t);
    puts("");
    char q[20];
    strncpy(q,"abc",10);
    H(q,10);
    strcpy(s,"12");
    strcat(s,"34");
    strncat(s,"5678",2);
    puts(s);
    char*d=strdup("dup");
    puts(d);
    free(d);
    strlcpy(q,"overflowing",6);
    puts(q);
    for(int c=-1;c<256;c++) {
        int v=(!!isalpha(c))|(!!isdigit(c))<<1|(!!isalnum(c))<<2|(!!isspace(c))<<3|(!!isupper(c))<<4|(!!islower(c))<<5|(!!ispunct(c))<<6|(!!isprint(c))<<7|(!!iscntrl(c))<<8|(!!isxdigit(c))<<9|(!!isgraph(c))<<10;
        H(&v,4);
        v=toupper(c)^tolower(c)<<8;
        H(&v,4);
    }
    printf("ctype %08x\n",h);
    for(unsigned c=0;c<0x20000;c+=3) {
        int v=(!!iswalpha(c))|(!!iswpunct(c))<<1|(!!iswspace(c))<<2|(!!iswupper(c))<<3|(!!iswlower(c))<<4|(!!iswprint(c))<<5;
        H(&v,4);
        v=towupper(c);
        H(&v,4);
        v=towlower(c);
        H(&v,4);
        v=wcwidth(c);
        H(&v,4);
    }
    printf("wctype %08x\n",h);
    int v[500];
    for(int i=0;i<500;i++) v[i]=rand()%1000;
    H(v,2000);
    qsort(v,500,4,cmp);
    for(int i=1;i<500;i++) if(v[i-1]>v[i]) puts("BAD");
    H(v,2000);
    int dir=-1;
    qsort_r(v,500,4,cmpr,&dir);
    H(v,2000);
    int key=v[7];
    int*f=lfind(&key,v,&(size_t){500},4,cmp);
    printf("sort %08x %d\n",h,(int)(f-v)<=7);
    regex_t re;
    regmatch_t m[4];
    int r=regcomp(&re,"^([a-z]+)([0-9]*)[[:space:]]*(x|yy)$",REG_EXTENDED);
    r=regexec(&re,"abc123  yy",4,m,0);
    printf("%d %d-%d %d-%d %d-%d\n",r,(int)m[1].rm_so,(int)m[1].rm_eo,(int)m[2].rm_so,(int)m[2].rm_eo,(int)m[3].rm_so,(int)m[3].rm_eo);
    printf("%d\n",regexec(&re,"abc 1",4,m,0));
    regfree(&re);
    r=regcomp(&re,"a[",0);
    regerror(r,&re,s,64);
    puts(s);
    r=regcomp(&re,"\\(a*\\)b\\1",0);
    r=regexec(&re,"xaabaac",4,m,0);
    printf("%d %d %d\n",r,(int)m[0].rm_so,(int)m[0].rm_eo);
    regfree(&re);
    printf("%d %d %d\n",fnmatch("*.c","x.c",0),fnmatch("[a-c]?*","bz",0),fnmatch("a/*","a/b/c",FNM_PATHNAME));
    void*root=0;
    char*ws[]={"m","c","x","a","d","z","q"};
    for(int i=0;i<7;i++) tsearch(ws[i],&root,cs);
    twalk(root,walk);
    puts("");
    tdelete("c",&root,cs);
    twalk(root,walk);
    puts("");
    hcreate(10);
    hsearch((ENTRY){"k","v"},ENTER);
    printf("%s\n",(char*)hsearch((ENTRY){"k",0},FIND)->data);
    hdestroy();
    setenv("TZ","CET-1CEST,M3.5.0,M10.5.0/3",1);
    tzset();
    for(int64_t t=-3000000000LL;t<5000000000LL;t+=777777777) {
        time_t tt=t;
        struct tm x;
        localtime_r(&tt,&x);
        strftime(s,64,"%Y-%m-%d %H:%M:%S %Z %j %U %a %b",&x);
        puts(s);
        if(mktime(&x)!=tt) puts("mktime");
    }
    struct tm x={0};
    char*e=strptime("2024-02-29 13:14:15","%Y-%m-%d %H:%M:%S",&x);
    long long tg=timegm(&x);
    printf("%d %d %d %lld\n",*e,x.tm_wday,x.tm_yday,tg);
    fputs(asctime(&x),stdout);
    char p1[]="/usr/lib/x.so",p2[]="/usr/lib/x.so";
    printf("%s %s\n",basename(p1),dirname(p2));
    puts(crypt("pw","ab"));
    puts(crypt("pw","$1$salt"));
    puts(crypt("pw","$6$rounds=1000$saltsalt"));
    puts(crypt("pw","$5$rounds=1000$saltsalt"));
    puts(crypt("pw","$2a$04$abcdefghijklmnopqrstuu"));
    iconv_t cd=iconv_open("UTF-16BE","UTF-8");
    char in[]="h\xc3\xa9\xf0\x9f\x98\x80",*ip=in,*op=s;
    size_t il=strlen(in),ol=64;
    size_t ir=iconv(cd,&ip,&il,&op,&ol);
    printf("%zd %zu %zu",(ssize_t)ir,il,ol);
    for(char*z=s;z<op;z++) printf(" %02x",(unsigned char)*z);
    puts("");
    cd=iconv_open("UTF-8","SHIFT_JIS");
    char j[]="\x82\xa0\x88\x9f";
    ip=j;
    il=4;
    op=s;
    ol=64;
    iconv(cd,&ip,&il,&op,&ol);
    *op=0;
    puts(s);
    char*av[]={"p","-a","-b","val","--long=3","rest",0};
    struct option lo[]={{"long",1,0,'L'},{0}};
    int o;
    while((o=getopt_long(6,av,"ab:",lo,0))!=-1) printf("%c:%s ",o,optarg?optarg:"-");
    printf("%s\n",av[optind]);
    printf("%s %s\n",nl_langinfo(CODESET),nl_langinfo(DAY_3));
    {
        long r1=random(),r2=lrand48();
        double r3=drand48();
        int r4=rand();
        printf("%ld %ld %f %d\n",r1,r2,r3,r4);
    }
    uint32_t bs=ffs(0x80)+ffsll(1LL<<40);
    printf("%u\n",bs);
    printf("%s\n",a64l("zz")==l64a(0)[0]?"":"ok");
    return 0;
}
