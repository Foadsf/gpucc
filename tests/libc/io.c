#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <inttypes.h>
#include <wchar.h>
#include <locale.h>
#include <errno.h>
#include <limits.h>
#include <float.h>
#include <unistd.h>
#include <stddef.h>
int main(void) {
    char b[512];
    int n;
    const char*fi[]={"%d","%5d","%-8d|","%+d","% d","%08d","%.5d","%x","%#x","%X","%o","%#o","%u","%hhd","%hd","%5.3d"};
    int iv[]={0,1,-1,42,-12345,INT_MAX,INT_MIN,255,65535};
    for(int i=0;i<16;i++) {
        for(int j=0;j<9;j++) {
            printf(fi[i],iv[j]);
            putchar(' ');
        }
        puts("");
    }
    const char*ff[]={"%f","%e","%g","%a","%.0f","%.3f","%10.2f","%-12.4e|","%+g","%#g","%.15g","%.17g","%G","%A","%.1a","%020.5f"};
    double dv[]={0,-0.0,1,-1.5,0.1,1e300,1e-300,5e-324,123456789.125,DBL_MAX,1.0/0,-1.0/0,2.5,3.5,1e15,9.995};
    for(int i=0;i<16;i++) {
        for(int j=0;j<16;j++) {
            printf(ff[i],dv[j]);
            putchar(' ');
        }
        puts("");
    }
    printf("%ld %lld %zu %jd %td %p %c %s %.3s %10s %-10s| %% %n\n",123456789012L,-5LL,(size_t)7,(intmax_t)-9,(ptrdiff_t)3,(void*)0x1234,'z',"str","trunc","right","left",&n);
    printf("%d\n",n);
    printf("%2$s %1$s %3$*4$d\n","a","b",5,4);
    printf("%Lf %Lg\n",(long double)3.25,(long double)1e-5);
    printf("%*d %.*f\n",-6,3,2,1.005);
    const char*sd[]={"1.5","0x1.8p3","-inf","nan","1e400","1e-400","123456789012345678901234567890","0.1","2.2250738585072011e-308","4.9e-324","  +7.25abc",".5","1e","9007199254740993","0.30000000000000004"};
    for(int i=0;i<15;i++) {
        char*e;
        errno=0;
        double d=strtod(sd[i],&e);
        float f=strtof(sd[i],0);
        printf("%.17g %.9g %d %d\n",d,f,(int)(e-sd[i]),errno);
    }
    const char*sl[]={"0","-17","0x1f","077","9223372036854775807","9223372036854775808","-9223372036854775809","zz","12abc","18446744073709551615"};
    for(int i=0;i<10;i++) {
        char*e;
        errno=0;
        long l=strtol(sl[i],&e,0);
        int er=errno;
        errno=0;
        unsigned long u=strtoul(sl[i],0,0);
        int e2=errno;
        long l3=strtol(sl[i],0,36);
        printf("%ld %d %d %lu %d %ld\n",l,er,(int)(e-sl[i]),u,e2,l3);
    }
    int a,c;
    float f;
    double d;
    char s[20],t[20];
    unsigned x;
    long l;
    n=sscanf("12 -7 3.5 2.25 word [abc] ff 99","%d%d%f%lf%s [%[a-c]]%x%ld",&a,&c,&f,&d,s,t,&x,&l);
    printf("%d %d %d %g %g %s %s %x %ld\n",n,a,c,f,d,s,t,x,l);
    n=sscanf("abc","%d",&a);
    printf("%d\n",n);
    n=sscanf("5:6","%d:%d%n",&a,&c,&x);
    printf("%d %d %d %d\n",n,a,c,x);
    FILE*fp=tmpfile();
    for(int i=0;i<3000;i++) fprintf(fp,"line %d\n",i);
    printf("%ld\n",ftell(fp));
    rewind(fp);
    long sum=0;
    while(fgets(b,sizeof b,fp)) sum+=atoi(b+5);
    printf("%ld %d\n",sum,feof(fp));
    fseek(fp,100,SEEK_SET);
    fread(b,1,10,fp);
    b[10]=0;
    for(char*q=b;*q;q++) if(*q=='\n')*q='~';
    puts(b);
    ungetc('Q',fp);
    printf("%c\n",getc(fp));
    fclose(fp);
    char*mp=0;
    size_t ms;
    fp=open_memstream(&mp,&ms);
    fprintf(fp,"%05.1f%s",2.25,"mem");
    fclose(fp);
    printf("%s %zu\n",mp,ms);
    free(mp);
    fp=fmemopen("one\ntwo\n",8,"r");
    char*line=0;
    size_t cap=0;
    ssize_t r;
    while((r=getline(&line,&cap,fp))>0) printf("%zd %s",r,line);
    fclose(fp);
    free(line);
    setlocale(LC_ALL,"C.UTF-8");
    wchar_t w[32];
    n=mbstowcs(w,"h\xc3\xa9\xe2\x82\xac\xf0\x9f\x98\x80",32);
    printf("%d %x %x %x %x\n",n,w[0],w[1],w[2],w[3]);
    printf("%ls|%lc\n",w,w[2]);
    swprintf(w,32,L"%d-%ls-%.2f",5,L"wide",1.5);
    printf("%ls %zu\n",w,wcslen(w));
    printf("%ld\n",wcstol(L"-99x",0,10));
    perror("p");
    errno=ENOENT;
    perror("q");
    printf("%s|%s\n",strerror(EACCES),strsignal(11));
    return 0;
}
