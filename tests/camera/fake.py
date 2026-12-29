"""Local HTTP camera fixtures. Bind IPv4 loopback only. No network lookups, no camera needed."""
import argparse
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import socket
import threading
import time
from urllib.parse import urlsplit
from sony_mock import sony_reply

SAMPLE = (Path(__file__).resolve().parents[2] / "app/src/main/assets/demo.jpg").read_bytes()


class CameraServer(ThreadingHTTPServer):
    def __init__(self, port=0, pictures=5, verbose=False):
        super().__init__(("127.0.0.1", port), Handler)
        self.count = pictures
        self.verbose = verbose
        self.shots = 0
        self.props = dict(exposureMode="P", battery=94, sv="250", av="2.8", tv="1.125",
                          svList=["100","125","200","250","320","400","800","1600","auto"], avList=[], tvList=[],
                          WBMode="auto", WBModeList=["auto","multiAuto","daylight","cloud","shade","tungsten"],
                          xv="0.0",xvList=["-1.0","-0.7","-0.3","0.0","+0.3","+0.7","+1.0"],
                          focusMode="af",focusSetting="multiauto_center",focusEffectiveArea=[68,64],
                          focusSettingList=["multiauto_center","multiauto","spot","pinpoint"],
                          effect="off",effectList=["off","efc_posiFilm","efc_monochrome","col_vivid"])
        self.pending = threading.Event()
        self.release = threading.Event()
        self.fault = ""
        self.canon_live = False
        self.canon_settings = {
            "iso": dict(value="200",ability=["100","200","400","auto"]),
            "wb": dict(value="auto",ability=["auto","daylight","cloudy","tungsten"])
        }
        self.sony_settings = {}
        self.mixed = False
        self.deleted = set()
        self.calls = []
        self.img = SAMPLE
        self.thumb = SAMPLE
        self.live = SAMPLE

    def capture(self):
        self.shots += 1
        self.count += 1


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        if self.server.verbose:
            super().log_message(*args)

    def handle(self):
        try:
            super().handle()
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass

    def respond(self, data, mime=None, status=200):
        if mime is None:
            mime = "application/json"
            data = json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type",mime)
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def photo(self):
        body = self.server.img
        if self.server.fault in ("truncated","stall"):
            self.send_response(200)
            self.send_header("Content-Type","image/jpeg")
            self.send_header("Content-Length",str(len(body)))
            self.end_headers()
            self.wfile.write(body[:65536])
            self.wfile.flush()
            self.server.pending.set()
            if self.server.fault=="stall":
                self.server.release.wait(8)
            self.close_connection=True
            self.connection.shutdown(socket.SHUT_WR)
        elif self.server.fault=="short":
            self.respond(body[:512],"image/jpeg")
        elif self.server.fault=="html":
            self.respond(b"<html>not a photo</html>","text/html")
        elif self.server.fault=="redirect":
            self.send_response(302)
            self.send_header("Location","/unexpected")
            self.send_header("Content-Length","0")
            self.end_headers()
        else:
            self.respond(body,"image/jpeg")

    def feed(self,sony=False):
        self.send_response(200)
        self.send_header("Content-Type","application/octet-stream" if sony else
                         "multipart/x-mixed-replace; boundary=icyan")
        self.send_header("Connection","close")
        self.end_headers()
        self.close_connection=True
        img = self.server.live
        if sony:
            prefix=(b"\xff\x01" + b"\0"*6 + b"$5hy" + len(img).to_bytes(3,"big") + b"\0"*121)
        else:
            prefix=(b"--icyan\r\nContent-Type: image/jpeg\r\nContent-Length: " +
                    str(len(img)).encode()+b"\r\n\r\n")
        while not self.server.release.is_set():
            # Deliberately split JPEG markers across writes.
            self.wfile.write(prefix+img[:1])
            self.wfile.write(img[1:-1])
            self.wfile.write(img[-1:] + (b"" if sony else b"\r\n"))
            self.wfile.flush()
            time.sleep(.15)

    def do_GET(self):
        self.server.calls.append(self.path)
        request=urlsplit(self.path)
        path=request.path
        if path=="/v1/props":
            if self.server.fault=="denied":
                self.respond({"errCode":403},status=403)
            elif self.server.fault=="busy":
                self.respond({},status=503)
            else:
                self.respond({**self.server.props,"model":"RICOH GR IIIx HDF · TEST","errCode":200,
                              "storages":[dict(equipped=True,available=True,writable=True,name="in",
                                 remain=0 if self.server.fault=="full" else 82-self.server.shots)]})
        elif path=="/v1/photos":
            files=[{"name":"R%07d.JPG"%i, "size":len(self.server.img)}
                   for i in range(1,self.server.count+1)]
            if self.server.mixed:
                files.extend(dict(name=name,size=len(self.server.img)) for name in
                    ["R0000001.DNG","SAMPLE01.MP4","SAMPLE02.MOV","SAMPLE03.MTS","SAMPLE04.MXF"])
            files=[item for item in files if item["name"] not in self.server.deleted]
            files+=["../skip.JPG","./movie.MOV",".DS_Store"]
            self.respond({"dirs":[{"name":"100RICOH","files":files}],"errCode":200})
        elif path.startswith("/v1/photos/100RICOH/"):
            if path.endswith("/info"):
                self.respond({"dir":"100RICOH","file":path.split("/")[-2],"size":len(self.server.img),
                              "errCode":200,"protected":self.server.fault=="protected"})
            elif request.query=="size=thumb":
                self.respond(self.server.thumb,"image/jpeg")
            else:
                self.photo()
        elif path=="/v1/liveview":
            self.feed()
        elif path=="/ccapi":
            self.respond({"ver110":[{"path":"/ccapi/ver110/"+s,"delete":s=="contents" and self.server.fault!="readonly"} for s in [
                "contents","shooting/liveview","shooting/liveview/flip","shooting/control/shutterbutton"
            ]]+[{"path":"/shooting/settings","get":True}]+[
                {"path":"/shooting/settings/"+s,"put":self.server.fault!="readonly"}
                for s in self.server.canon_settings]})
        elif path=="/ccapi/ver110/shooting/settings":
            self.respond(self.server.canon_settings)
        elif path.startswith("/ccapi/ver110/shooting/settings/"):
            self.respond(self.server.canon_settings[path.split("/")[-1]])
        elif path=="/ccapi/ver110/contents":
            self.respond({"path":[path+"/card1"]})
        elif path=="/ccapi/ver110/contents/card1":
            self.respond({"directories":[{"path":path+"/100CANON"}]})
        elif path=="/ccapi/ver110/contents/card1/100CANON":
            self.respond({"contents":[] if self.server.deleted else [{"url":path+"/IMG_0001.JPG"}]})
        elif path=="/ccapi/ver110/contents/card1/100CANON/IMG_0001.JPG":
            if request.query=="kind=thumbnail":
                self.respond(self.server.thumb,"image/jpeg")
            else:
                self.photo()
        elif path=="/ccapi/ver110/shooting/liveview/flip" and self.server.canon_live:
            self.respond(self.server.live,"image/jpeg")
        elif path=="/sony/frame":
            self.feed(sony=True)
        elif path=="/sony/thumbnail":
            self.respond(self.server.thumb,"image/jpeg")
        elif path=="/sony/original":
            self.photo()
        else:
            self.respond({},status=404)

    def do_PUT(self):
        body=self.rfile.read(int(self.headers.get("Content-Length",0))).decode()
        self.server.calls.append("PUT "+self.path)
        if self.path.startswith("/ccapi/ver110/shooting/settings/"):
            assert self.headers["Content-Type"]=="application/json"
            item=self.server.canon_settings[self.path.split("/")[-1]]
            value=json.loads(body)["value"]
            if self.server.fault=="readonly" or value not in item["ability"]:
                self.respond({},status=400)
            else:
                if self.server.fault!="ignored":
                    item["value"]=value
                self.send_response(204)
                self.end_headers()
            return
        name,_,value=body.partition("=")
        if (self.path not in ("/v1/params/camera","/v1/params/lens") or
            value not in self.server.props.get(name+"List",[])):
            self.respond({"errCode":400},status=400)
            return
        if self.server.fault!="ignored":
            self.server.props[name]=value
        self.respond({"errCode":200})

    def do_POST(self):
        data=self.rfile.read(int(self.headers.get("Content-Length",0)))
        self.server.calls.append(self.path)
        if self.path=="/v1/lens/focus":
            self.respond({"errCode":200,"focused":data.startswith(b"pos=")})
        elif self.path=="/v1/camera/shoot":
            if self.server.fault=="no_focus":
                self.respond({"errCode":200,"captured":False})
            else:
                self.server.capture()
                self.respond({"errCode":200,"captured":True})
        elif self.path=="/ccapi/ver110/shooting/liveview":
            self.server.canon_live=True
            self.respond({})
        elif self.path=="/ccapi/ver110/shooting/control/shutterbutton":
            self.server.capture()
            self.respond({})
        elif self.path in ("/sony/camera","/sony/avContent"):
            call=json.loads(data)
            host="http://"+self.headers["Host"]
            self.server.calls.append(call["method"])
            remote=host if self.server.fault!="remote" else "http://203.0.113.1"
            values={
                "getApplicationInfo":["Smart Remote Control","1.0"],
                "getSourceList":[[{"source":"storage:memoryCard1"}]],
                "getContentList":[[{"content":{"thumbnailUrl":host+"/sony/thumbnail",
                                     "original":[{"url":remote+"/sony/original","fileName":"DSC0001.JPG"}]}}]],
                "setCameraFunction":[0], "startRecMode":[0],"startLiveview":[host+"/sony/frame"],
                "stopLiveview":[0], "actTakePicture":[[host+"/sony/original"]]
            }
            if call["method"]=="actTakePicture":
                self.server.capture()
            if call["method"]=="getContentList":
                row=values["getContentList"][0][0]
                row.update(uri="image:content?contentId=0001",isProtected=self.server.fault=="protected")
                if self.server.fault=="grouped":
                    row["content"]["original"].append({"url":host+"/sony/original","fileName":"DSC0001.ARW"})
                if self.server.deleted:
                    values["getContentList"]=[[]]
            if call["method"]=="deleteContent":
                assert call["params"]==[{"uri":["image:content?contentId=0001"]}] and call["version"]=="1.1"
                self.server.deleted.add("DSC0001.JPG")
                values["deleteContent"]=[]
            reply=sony_reply(call["method"],call["params"],self.server.sony_settings)
            if reply is not None:
                values[call["method"]]=reply
            if call["method"] in values:
                self.respond({"id":call["id"],"result":values[call["method"]]})
            else:
                self.respond({"id":call["id"],"error":[12,"unsupported"]})
        else:
            self.respond({},status=404)

    def do_DELETE(self):
        self.server.calls.append("DELETE "+self.path)
        if self.path.startswith("/v1/photos/100RICOH/"):
            name=self.path.split("/")[-1]
            if not name.endswith((".JPG",".DNG")) or self.server.fault=="deny_delete":
                self.respond({},status=405)
                return
            if self.server.fault!="ignored":
                self.server.deleted.add(name)
            self.respond({"errCode":200})
        elif self.path=="/ccapi/ver110/contents/card1/100CANON/IMG_0001.JPG":
            self.server.deleted.add("IMG_0001.JPG")
            self.respond({})
        elif self.path=="/ccapi/ver110/shooting/liveview":
            self.server.canon_live=False
            self.respond({})
        else:
            self.respond({},status=405)


def main():
    opts=argparse.ArgumentParser()
    opts.add_argument("--port",type=int,default=18763)
    opts.add_argument("--pictures",type=int,default=5)
    opts.add_argument("--mixed",action="store_true")
    opts.add_argument("--image",type=Path,help="Optional local test JPEG file")
    opts.add_argument("--quiet",action="store_true")
    args=opts.parse_args()
    with CameraServer(args.port,args.pictures,not args.quiet) as server:
        server.mixed=args.mixed
        if args.image:
            server.img=server.thumb=server.live=args.image.read_bytes()
        print("RICOH GR HTTP fixture, 127.0.0.1:%d, Android emulator 10.0.2.2:%d" %
              (server.server_port,server.server_port),flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            server.release.set()


if __name__=="__main__":
    main()
