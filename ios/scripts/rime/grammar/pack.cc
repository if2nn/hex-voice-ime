// Packs "ngram value" lines into a Rime grammar file (Rime::Grammar/1.0), as librime-octagram's build_grammar does.
#include "darts.h"
#include <cstdio>
#include <cstdint>
#include <cmath>
#include <cstring>
#include <string>
#include <vector>
#include <algorithm>
#include <iostream>
static std::string enc(const std::string&s){ std::string o; const unsigned char*p=(const unsigned char*)s.data(),*e=p+s.size();
  while(p<e){ uint32_t u; if(*p<0x80)u=*p++; else if((*p&0xE0)==0xC0){u=((*p&0x1F)<<6)|(p[1]&0x3F);p+=2;} else if((*p&0xF0)==0xE0){u=((*p&0x0F)<<12)|((p[1]&0x3F)<<6)|(p[2]&0x3F);p+=3;} else {u=((*p&7)<<18)|((p[1]&0x3F)<<12)|((p[2]&0x3F)<<6)|(p[3]&0x3F);p+=4;}
    if(u<0x80){ o+=char(u==0?0xE0:u);} else if(u>=0x4000&&u<0xA000){ if((u&0xFF)==0){o+=char(0xE1);o+=char((u>>8)+0x40);} else {o+=char((u>>8)+0x40);o+=char(u&0xFF);} }
    else { int bits=32; while(bits>0&&(u&0xFE000000)==0){bits-=7;u<<=7;} int n=(bits+6)/7; o+=char(0xE0|n); while(n-->0){o+=char(((u>>25)&0x7F)|0x80);u<<=7;} } }
  return o; }
int main(int argc,char**argv){
  std::vector<std::pair<std::string,int>> d; std::string k; double v;
  while(std::cin>>k>>v) d.push_back({enc(k),std::max(0,int(std::log(v)*10000))});
  std::sort(d.begin(),d.end());
  d.erase(std::unique(d.begin(),d.end(),[](auto&a,auto&b){return a.first==b.first;}),d.end());
  std::vector<const char*> keys; std::vector<int> vals; for(auto&x:d){keys.push_back(x.first.c_str());vals.push_back(x.second);}
  Darts::DoubleArray t; if(t.build(keys.size(),keys.data(),nullptr,vals.data())) return 1;
  struct { char format[32]; uint32_t checksum; uint32_t size; int32_t off; } m; memset(&m,0,sizeof m);
  strcpy(m.format,"Rime::Grammar/1.0"); m.size=t.size(); m.off=4;   // the array follows the header
  FILE*f=fopen(argv[1],"wb"); fwrite(&m,sizeof m,1,f); fwrite(t.array(),1,t.total_size(),f); fclose(f);
  fprintf(stderr,"%zu keys, %zu bytes\n",keys.size(),t.total_size()+sizeof m); }
