// Included inside Camera. A deletion consumes the selection once, even if
// the connection drops before an acknowledgement. Never retry a write.
    static constexpr const char *unknownDelete="删除结果未确认，请刷新相册或在机身核对";
    static constexpr const char *stalePhoto="文件已变化或受保护，请刷新相册重新选择";
    void erasePhoto(int64_t id,const string &name){
        auto candidate=deleteCandidates.find(id);
        if(live || candidate==deleteCandidates.end() || name.empty() ||
           candidate->second!=name || mediaKind(name)=="video")fail(stalePhoto);
        deleteCandidates.clear();
        if(nk){
            if(id<=0 || id>=0xffffffffLL)fail(stalePhoto);
            if(nk_delete(nk,uint32_t(id)))fail(nk_error(nk));
            return;
        }
        if(id<=baseId || uint64_t(id-baseId)>shots.size())fail(stalePhoto);
        const Photo p=shots[id-baseId-1];
        if(!p.deletable || p.name!=name || p.kind=="video" || !safeName(name))fail(stalePhoto);
        if(brand=="sony"){
            if(p.position<0 || p.uri.rfind("image:content?contentId=",0)!=0)fail(stalePhoto);
            auto same=[&]{
                J q={{"uri",sonySource},{"stIdx",p.position},{"cnt",1},{"view","flat"},{"sort","descending"}};
                auto r=rpc("getContentList",J::array({q}),"avContent","1.3");
                if(r.empty() || !r[0].is_array())fail(unknownDelete);
                if(r[0].empty() || field(r[0][0],"uri")!=p.uri)return false;
                auto &item=r[0][0];
                auto &original=item["content"]["original"];
                if(isProtected(item) || !original.is_array() || original.size()!=1 ||
                   field(original[0],"fileName")!=name)fail(stalePhoto);
                return true;
            };
            if(!same())fail(stalePhoto);
            rpc("deleteContent",J::array({J{{"uri",J::array({p.uri})}}}),"avContent","1.1");
            try{
                for(int tries=0;tries<3;tries++){
                    this_thread::sleep_for(chrono::milliseconds(200));
                    if(!same())return;
                }
            }catch(...){fail(unknownDelete);}
            fail(unknownDelete);
        }
        const auto &url=p.source.path;
        auto slash=url.rfind('/');
        if(p.source.port!=port || slash==string::npos || url.substr(slash+1)!=name ||
           url.find_first_of("?#%")!=string::npos)fail(stalePhoto);
        auto folder=url.substr(0,slash);
        auto dir=folder.substr(folder.rfind('/')+1);
        if(!safeName(dir))fail(stalePhoto);
        if(brand=="ricoh"){
            if(folder!="/v1/photos/"+dir)fail(stalePhoto);
            auto meta=request(url+"/info");
            if(field(meta,"file")!=name || field(meta,"dir")!=dir || isProtected(meta) ||
               (p.size>0 && meta.value("size",p.size)!=p.size))fail(stalePhoto);
        }else if(brand=="canon"){
            auto prefix=canon("/contents")+"/";
            if(!canonDelete || folder.rfind(prefix,0)!=0 ||
               !safeName(folder.substr(prefix.size(),folder.size()-dir.size()-prefix.size()-1)))fail(stalePhoto);
            auto items=canonChildren(path(folder));
            if(none_of(items.begin(),items.end(),[&](const Resource &r){return r.path==url;}))fail(stalePhoto);
        }else fail(stalePhoto);
        try{
            request(url,"DELETE");
        }catch(const Failure &e){
            if(e.text.find("HTTP 405")!=string::npos || e.text.find("HTTP 404")!=string::npos ||
               e.text.find("HTTP 501")!=string::npos)fail("机身未开放此文件的远程删除，请在相机上处理");
            fail("机身未确认删除，请检查保护状态并刷新相册");
        }
        try{
            auto contents=request(brand=="ricoh"?"/v1/photos":folder);
            if(brand=="ricoh"){
                if(!contents["dirs"].is_array())fail(unknownDelete);
                for(auto &d:contents["dirs"])if(field(d,"name")==dir){
                    if(!d["files"].is_array())fail(unknownDelete);
                    for(auto &f:d["files"])if(f==name || field(f,"name")==name)fail(unknownDelete);
                }
            }else{
                bool valid=false;
                for(auto k:{"path","url","contents"})if(contents[k].is_array()){
                    valid=true;
                    for(auto &v:contents[k]){
                        string item=v.is_string()?v.get<string>():field(v,"path");
                        if(item.empty())item=field(v,"url");
                        if(item.empty() || path(item).path==url)fail(unknownDelete);
                    }
                }
                if(!valid)fail(unknownDelete);
            }
        }catch(...){fail(unknownDelete);}
    }
