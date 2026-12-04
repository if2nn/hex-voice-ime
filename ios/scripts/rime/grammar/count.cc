// Counts runs of 2..N Han characters in sentence files; prints "ngram count" for count >= T.
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <string>
#include <vector>
#include <unordered_map>
int main(int argc,char**argv){
  int T=atoi(argv[1]); int N=atoi(argv[2]);
  std::vector<std::unordered_map<uint64_t,uint32_t>> m(N+1);
  for(int n=3;n<=N;n++) m[n].reserve(60000000);
  char*line=nullptr; size_t cap=0; ssize_t len;
  for(int a=3;a<argc;a++){ FILE*f=fopen(argv[a],"r"); if(!f) continue;
    while((len=getline(&line,&cap,f))>0){
      std::vector<uint16_t> run; const unsigned char*p=(unsigned char*)line,*e=p+len;
      auto flush=[&]{ size_t L=run.size();
        for(size_t i=0;i<L;i++){ uint64_t k=run[i]; m[1][k]++; for(int n=2;n<=N&&i+n<=L;n++){ k=(k<<16)|run[i+n-1]; m[n][k]++; } }
        run.clear(); };
      while(p<e){ uint32_t u; if(*p<0x80){u=*p++;} else if((*p&0xE0)==0xC0&&p+1<e){u=((*p&0x1F)<<6)|(p[1]&0x3F);p+=2;} else if((*p&0xF0)==0xE0&&p+2<e){u=((*p&0x0F)<<12)|((p[1]&0x3F)<<6)|(p[2]&0x3F);p+=3;} else {u=0;p+=4;}
        if(u>=0x4E00&&u<=0x9FFF) run.push_back(u); else flush(); }
      flush(); }
    fclose(f); }
  for(int n=1;n<=N;n++) for(auto&kv:m[n]) if((int)kv.second>=T){ std::string s; for(int i=n-1;i>=0;i--){ uint32_t u=(kv.first>>(16*i))&0xFFFF; s+=char(0xE0|(u>>12)); s+=char(0x80|((u>>6)&0x3F)); s+=char(0x80|(u&0x3F)); } printf("%s %u\n",s.c_str(),kv.second); }
}
