"""Compile both camera transports and exercise the same C entry points as the apps."""
import ctypes as ct
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from contextlib import contextmanager

from fake import CameraServer, SAMPLE

ROOT=Path(__file__).resolve().parents[2]
CONNECT, LIST, THUMB, DOWNLOAD, START, FRAME, STOP, SHOOT=range(8)
CONTROLS, ADJUST, FOCUS=range(8,11)
DELETE=11
GUID=b"12345678-1234-5678-9abc-112233445566"


def compile_library(folder):
    cpp=ROOT/"app/src/main/cpp"
    name=folder/("cam.dylib" if sys.platform=="darwin" else "cam.so")
    subprocess.run([os.environ.get("CXX","c++"),"-std=c++17","-DICYAN_CAMERA_TEST=1",
                    "-Wall","-Wextra","-pthread","-shared","-fPIC",str(cpp/"nikon_wifi.cpp"),
                    str(cpp/"camera_wifi.cpp"),"-o",str(name)],check=True)
    api=ct.CDLL(str(name))
    ptr=ct.c_void_p
    string=ct.c_char_p
    api.cw_create.argtypes=[string,string,string,ct.c_uint64]
    api.cw_create.restype=ptr
    api.cw_nikon_preview.argtypes=[ptr,ct.c_int,ct.POINTER(ptr),ct.POINTER(ct.c_size_t)]
    api.cw_nikon_preview.restype=ct.c_int
    api.cw_call.argtypes=[ptr,ct.c_int,ct.c_int64,string]
    api.cw_call.restype=ct.c_int
    api.cw_text.argtypes=[ptr]
    api.cw_text.restype=string
    api.cw_received.argtypes=[ptr]
    api.cw_received.restype=ct.c_int64
    api.cw_destroy.argtypes=[ptr]
    api.cw_destroy.restype=None
    api.cw_cancel.argtypes=[ptr]
    api.cw_cancel.restype=None
    return api


@contextmanager
def http_camera():
    with CameraServer(pictures=40) as server:
        t=threading.Thread(target=server.serve_forever,args=(.02,),daemon=True)
        t.start()
        try:
            yield server
        finally:
            server.release.set()
            server.shutdown()
            t.join()


@contextmanager
def session(lib,brand,endpoint):
    ctx=lib.cw_create(brand.encode(),endpoint.encode(),GUID,0)
    assert ctx

    def call(op,item=0,path=None,fail=False):
        rc=lib.cw_call(ctx,op,item,os.fsencode(path) if path else None)
        result=lib.cw_text(ctx).decode()
        assert (rc!=0)==fail,(brand,op,rc,result)
        assert not fail or result
        return result
    try:
        yield call,ctx
    finally:
        lib.cw_destroy(ctx)


def connect_http(lib,server,brand):
    return session(lib,brand,"127.0.0.1:%d"%server.server_port)


def normal(lib,brand,folder):
    with http_camera() as server,connect_http(lib,server,brand) as (call,ctx):
        assert brand.upper() in call(CONNECT).upper()
        first=json.loads(call(LIST))
        pic=first["items"][0]
        if brand=="ricoh":
            assert first["next"]==36 and len(first["items"])==36
            assert pic["name"]=="R0000040.JPG"
            last=json.loads(call(LIST,36))
            assert len(last["items"])==4 and last["next"]==-1
        else:
            assert len(first["items"])==1 and first["next"]==-1
        thumb=folder/(brand+"-thumb.jpg")
        call(THUMB,pic["id"],thumb)
        assert thumb.read_bytes()==SAMPLE
        call(START)
        for i in range(3):
            file=folder/(brand+"-frame%d.jpg"%i)
            call(FRAME,path=file)
            assert file.read_bytes()==SAMPLE
        call(SHOOT)
        call(STOP)
        assert server.shots==1
        gallery=json.loads(call(LIST))
        if brand=="ricoh":
            assert gallery["items"][0]["name"]=="R0000041.JPG"
        if brand=="canon":
            assert not server.canon_live
        if brand=="sony":
            assert "stopLiveview" in server.calls
        file=folder/(brand+"-copy.jpg")
        call(DOWNLOAD,gallery["items"][0]["id"],file)
        assert lib.cw_received(ctx)==len(SAMPLE)
        assert file.read_bytes()==SAMPLE
        # Existing destinations must survive a second download.
        call(DOWNLOAD,pic["id"],file,True)
        assert file.read_bytes()==SAMPLE
        assert all("DELETE " not in route or "liveview" in route for route in server.calls)
    print(brand, "OK")


def exceptional(lib,fault,folder):
    brand="sony" if fault=="remote" else "ricoh"
    with http_camera() as server,connect_http(lib,server,brand) as (call,ctx):
        server.fault=fault
        if fault in ("denied","busy"):
            call(CONNECT,fail=True)
        else:
            call(CONNECT)
            if fault=="remote":
                assert "地址" in call(LIST,fail=True)
            elif fault=="no_focus":
                call(SHOOT,fail=True)
                assert server.calls.count("/v1/camera/shoot")==1 and server.shots==0
            else:
                call(LIST)
                target=folder/"failed.jpg"
                if fault=="stall":
                    codes=[]
                    work=threading.Thread(target=lambda: codes.append(
                        lib.cw_call(ctx,DOWNLOAD,1,os.fsencode(target))))
                    work.start()
                    assert server.pending.wait(2)
                    until=time.monotonic()+.7
                    while not lib.cw_received(ctx) and time.monotonic()<until:
                        time.sleep(.01)
                    assert 0 < lib.cw_received(ctx) < len(SAMPLE)
                    lib.cw_cancel(ctx)
                    work.join(1.5)
                    if work.is_alive():
                        server.release.set()
                        work.join()
                        raise AssertionError("cancel did not interrupt receive")
                    assert codes and codes[0]!=0
                else:
                    call(DOWNLOAD,1,target,True)
                assert not target.exists() and not list(folder.glob("*.part"))
                assert "/unexpected" not in server.calls
    print(fault,"OK")


def values(info):
    return {item["key"]: item["value"] for item in json.loads(info)["controls"]}


def adjust(call,key,value,fail=False):
    return call(ADJUST,path=json.dumps(dict(key=key,value=value)),fail=fail)


def ricoh_controls(lib):
    with http_camera() as server,connect_http(lib,server,"ricoh") as (call,_):
        call(CONNECT)
        info=json.loads(call(CONTROLS))
        assert info["remaining"]==82 and info["mode"]=="P"
        assert info["focus"] and info["battery"]
        call(FOCUS,50050,fail=True)
        call(START)
        call(FOCUS,50050)
        call(FOCUS,50099)
        call(FOCUS,50101,fail=True)
        for key,value in [("wb","daylight"),("iso","320"),("ev","-0.3"),("af","spot"),("look","efc_posiFilm")]:
            assert values(adjust(call,key,value))[key]==value
            assert values(call(CONTROLS))[key]==value
        puts=[v for v in server.calls if v.startswith("PUT ")]
        assert len(puts)==5
        for key,value in [("av","4.0"),("tv","1.30"),("wb","auto&sv=100"),("iso","300"),("invalid","auto")]:
            adjust(call,key,value,fail=True)
        assert [v for v in server.calls if v.startswith("PUT ")]==puts
        server.fault="ignored"
        adjust(call,"wb","auto",fail=True)
        assert values(call(CONTROLS))["wb"]=="daylight"
        server.fault="full"
        assert json.loads(call(CONTROLS))["remaining"]==0
        call(SHOOT,fail=True)
        assert server.shots==0 and "/v1/camera/shoot" not in server.calls
        call(STOP)
    print("ricoh controls, focus, readback and storage OK")


def other_controls(lib,brand):
    with http_camera() as server,connect_http(lib,server,brand) as (call,_):
        call(CONNECT)
        call(START)
        wb="daylight" if brand=="canon" else "Daylight"
        for key,value in [("iso","400"),("wb",wb)]:
            assert values(adjust(call,key,value))[key]==value
            assert values(call(CONTROLS))[key]==value
        adjust(call,"iso","1234",fail=True)
        if brand=="canon":
            server.fault="ignored"
            adjust(call,"wb","auto",fail=True)
        if brand=="sony":
            assert values(adjust(call,"wb","K:5500"))["wb"]=="K:5500"
            adjust(call,"wb","K:5555",fail=True)
            assert server.calls.count("setWhiteBalance")==2
        call(STOP)
    with http_camera() as server,connect_http(lib,server,brand) as (call,_):
        server.fault="readonly"
        server.sony_settings["readonly"]=True
        call(CONNECT)
        call(START)
        controls=json.loads(call(CONTROLS))["controls"]
        assert len(controls)>=2 and all(not item["choices"] for item in controls)
        adjust(call,"iso","400",fail=True)
        assert not any(v.startswith("PUT ") or v=="setIsoSpeedRate" for v in server.calls)
        call(STOP)
    print(brand,"ISO, WB, read-only settings OK")


def media_management(lib,folder):
    with http_camera() as server,connect_http(lib,server,"ricoh") as (call,_):
        server.mixed=True
        call(CONNECT)
        call(LIST,path="bogus",fail=True)
        page=json.loads(call(LIST,path="jpg"))
        assert len(page["items"])==36 and all(p["kind"]=="jpg" for p in page["items"])
        more=json.loads(call(LIST,page["next"],"jpg"))
        assert len(more["items"])==4 and more["next"]==-1
        prev=more["items"][-1]
        videos=json.loads(call(LIST,path="video"))["items"]
        assert len(videos)==4 and all(p["kind"]=="video" and not p["deletable"] for p in videos)
        for v in videos:
            call(DELETE,v["id"],v["name"],True)
            call(DOWNLOAD,v["id"],folder/"blocked.mov",True)
        call(DELETE,prev["id"],prev["name"],True)
        assert not (folder/"blocked.mov").exists()
        raw=json.loads(call(LIST,path="raw"))["items"]
        assert len(raw)==1 and raw[0]["name"]=="R0000001.DNG"
        name=raw[0]["name"]
        call(DELETE,raw[0]["id"],"R0000001.JPG",True)
        call(DELETE,0,name,True)
        assert not any(v.startswith("DELETE") for v in server.calls)
        for fault in ("protected","ignored","deny_delete",""):
            server.fault=fault
            target=json.loads(call(LIST,path="raw"))["items"][0]
            count=server.calls.count("DELETE /v1/photos/100RICOH/"+name)
            call(DELETE,target["id"],name,bool(fault))
            call(DELETE,target["id"],name,True)
            assert server.calls.count("DELETE /v1/photos/100RICOH/"+name)==count+int(fault!="protected")
        assert server.deleted=={name}
        assert json.loads(call(LIST,path="raw"))["items"]==[]
        assert "R0000001.JPG" in [p["name"] for p in json.loads(call(LIST,0,"jpg"))["items"]+
            json.loads(call(LIST,36,"jpg"))["items"]]
    print("ricoh media filters, pagination, safety and removal verification OK")
    for brand in ("canon","sony"):
        with http_camera() as server,connect_http(lib,server,brand) as (call,_):
            call(CONNECT)
            one=json.loads(call(LIST,path="jpg"))["items"][0]
            assert one["deletable"]
            call(DELETE,one["id"],one["name"])
            assert server.deleted=={one["name"]}
            assert not json.loads(call(LIST))["items"]
        with http_camera() as server,connect_http(lib,server,brand) as (call,_):
            server.fault="readonly" if brand=="canon" else "grouped"
            call(CONNECT)
            for p in json.loads(call(LIST))["items"]:
                assert not p["deletable"]
                call(DELETE,p["id"],p["name"],True)
            assert not server.deleted
        print(brand,"single-file delete and unsupported or grouped guard OK")


def nikon(lib,folder):
    spec=importlib.util.spec_from_file_location("ptp",ROOT/"tests/nikon/check.py")
    ptp=importlib.util.module_from_spec(spec)
    spec.loader.exec_module(ptp)
    server=ptp.Body("modern")
    with session(lib,"nikon","127.0.0.1:%d"%server.port) as (call,ctx):
        assert "NIKON" in call(CONNECT)
        photos=json.loads(call(LIST))["items"]
        assert [v["id"] for v in photos]==[ptp.JPEG,ptp.RAW,6]
        thumb=folder/"nikon-thumb.jpg"
        call(THUMB,ptp.RAW,thumb)
        assert thumb.read_bytes()==ptp.FRAME
        call(START)
        file=folder/"nikon-frame.jpg"
        call(FRAME,path=file)
        assert file.read_bytes()==ptp.FRAME
        assert "iso" in values(call(CONTROLS))
        assert values(adjust(call,"iso","100"))["iso"]=="100"
        adjust(call,"iso","abc",fail=True)
        call(SHOOT)
        call(STOP)
        assert json.loads(call(LIST))["items"][0]["id"]==ptp.NEW
        original=folder/"nikon-copy.nef"
        call(DOWNLOAD,ptp.RAW,original)
        assert lib.cw_received(ctx)==len(ptp.PHOTO)
        assert original.read_bytes()==ptp.PHOTO
    server.join(3)
    assert not server.fail and server.closed and server.shots==1
    print("nikon OK")
    demo=ptp.Body("modern",sample=SAMPLE)
    with session(lib,"nikon","127.0.0.1:%d"%demo.port) as (call,ctx):
        assert "[TEST]" in call(CONNECT)
        def memory_preview(op):
            address=ct.c_void_p()
            length=ct.c_size_t()
            assert lib.cw_nikon_preview(ctx,op,ct.byref(address),ct.byref(length))==0
            return ct.string_at(address,length.value)
        assert memory_preview(THUMB)==SAMPLE
        rows=json.loads(call(LIST))["items"]
        assert len(rows)==4
        call(THUMB,rows[0]["id"],folder/"nikon-demo-thumb.jpg")
        call(START)
        call(FRAME,path=folder/"nikon-demo-frame.jpg")
        assert memory_preview(FRAME)==SAMPLE
        assert memory_preview(FRAME)==SAMPLE
        call(SHOOT)
        call(STOP)
        rows=json.loads(call(LIST))["items"]
        assert len(rows)==5 and rows[0]["name"]=="DSC00005.JPG"
        path=folder/"nikon-demo.jpg"
        call(DOWNLOAD,rows[0]["id"],path)
        assert path.read_bytes()==SAMPLE
    demo.join(3)
    assert not demo.fail and demo.closed and demo.shots==1
    print("nikon JPEG fixture OK")
    mixed=ptp.Body("modern")
    with session(lib,"nikon","127.0.0.1:%d"%mixed.port) as (call,_):
        call(CONNECT)
        video=json.loads(call(LIST,path="video"))["items"]
        assert len(video)==1 and video[0]["id"]==6 and not video[0]["deletable"]
        call(DELETE,6,video[0]["name"],True)
        raw=json.loads(call(LIST,path="raw"))["items"][0]
        assert raw["id"]==ptp.RAW and raw["deletable"]
        call(DELETE,raw["id"],"wrong.NEF",True)
        call(DELETE,raw["id"],raw["name"])
        call(DELETE,raw["id"],raw["name"],True)
        assert not json.loads(call(LIST,path="raw"))["items"]
        assert json.loads(call(LIST,path="jpg"))["items"][0]["id"]==ptp.JPEG
    mixed.join(3)
    assert mixed.deletes==[ptp.RAW] and not mixed.fail
    print("nikon camera filters and single deletion OK")


def main():
    with tempfile.TemporaryDirectory() as work:
        folder=Path(work)
        lib=compile_library(folder)
        for host in ["camera.example","203.0.113.1","192.168.1.255","127.0.0.1:99999"]:
            with session(lib,"ricoh",host) as (call,_):
                call(CONNECT,fail=True)
        print("local address validation OK")
        for brand in ["ricoh","sony","canon"]:
            normal(lib,brand,folder)
        ricoh_controls(lib)
        media_management(lib,folder)
        for brand in ["canon","sony"]:
            other_controls(lib,brand)
        nikon(lib,folder)
        for fault in ["denied","busy","no_focus","truncated","short","redirect","html","remote","stall"]:
            exceptional(lib,fault,folder)


if __name__=="__main__":
    main()
