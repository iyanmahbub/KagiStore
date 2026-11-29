// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Browser upload page served by ``TransferHubServer``.
///
/// Kept apart from the HTTP routing so the template can be edited without scrolling
/// past the server state machine, and so it can be snapshot-tested on its own.
enum UploadPortalPage {
    static func render(accept: [String]) -> String {
        let acceptList = accept.map { ".\($0)" }.joined(separator: ",")
        let label = accept.map { $0.uppercased() }.joined(separator: ", ")
        return """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <title>Transfer files</title>
      <style>
        :root{color-scheme:light dark;font-family:-apple-system,
            BlinkMacSystemFont,
            "SF Pro Text",
            sans-serif;background:#f5f5f7;color:#1d1d1f}
        @media(prefers-color-scheme:dark){:root{background:#1c1c1e;color:#f5f5f7}}
        body{max-width:760px;margin:0 auto;padding:40px 20px;line-height:1.45}
        h1{font-size:32px;letter-spacing:-.04em;margin:0 0 8px}p{color:#6e6e73}
        .drop{border:1px dashed #86868b;border-radius:18px;padding:48px 20px;text-align:center;
          background:rgba(128,128,128,.06);transition:border-color .15s,background .15s}
        .drop.active{border-color:#007aff;background:rgba(0,122,255,.08)}
        button{border:0;border-radius:980px;background:#007aff;color:#fff;padding:11px 20px;
          font:inherit;font-weight:600;cursor:pointer}
        .credentials{display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));
          gap:12px;margin:20px 0}
        .credentials label{display:grid;gap:5px;color:#6e6e73;font-size:13px}
        .credentials input{width:100%;padding:10px;border:1px solid rgba(128,128,128,.4);
          border-radius:9px;background:transparent;color:inherit;font:inherit}
        #files{position:absolute;width:1px;height:1px;opacity:0}
        ul{padding:0;list-style:none}
        li{padding:10px 0;border-bottom:1px solid rgba(128,128,128,.25)}
      </style>
    </head>
    <body>
      <main><h1>Transfer files</h1><p>Choose a file or drop it here. Supported formats: \(label).</p>
        <div class="credentials">
          <label>Username<input id="username" type="text" autocomplete="username"></label>
          <label>Password<input id="password" type="password" autocomplete="current-password"></label>
        </div>
        <p>Credentials are used only for this page session. Basic Authentication is not encrypted over HTTP.</p>
        <section class="drop" id="drop"><p>Drop files to upload</p>
          <button id="choose" type="button">Choose files</button>
          <input id="files" type="file" multiple accept="\(acceptList)"></section>
        <ul id="status" aria-live="polite"></ul>
      </main>
      <script>
        const drop=document.getElementById('drop');
        const input=document.getElementById('files');
        const status=document.getElementById('status');
        const username=document.getElementById('username');
        const password=document.getElementById('password');
        document.getElementById('choose').addEventListener('click',()=>input.click());
        for(const event of ['dragenter','dragover'])drop.addEventListener(event,
                                                                          e=>{e.preventDefault();drop.classList.add('active')});
        for(const event of ['dragleave','drop'])drop.addEventListener(event,
                                                                      e=>{e.preventDefault();drop.classList.remove('active')});
        drop.addEventListener('drop',e=>upload(e.dataTransfer.files));
        input.addEventListener('change',()=>upload(input.files));
        function authorizationHeaders(){
          if(!username.value&&!password.value)return {};
          const bytes=new TextEncoder().encode(username.value+':'+password.value);
          const binary=Array.from(bytes,byte=>String.fromCharCode(byte)).join('');
          return {Authorization:'Basic '+btoa(binary)};
        }
        function upload(files){
          for(const file of files){
            const row=document.createElement('li');
            row.textContent='Uploading '+file.name;
            status.prepend(row);
            fetch('/upload?filename='+encodeURIComponent(file.name),
                                                         {method:'PUT',headers:authorizationHeaders(),body:file})
              .then(response=>{row.textContent=response.ok?
                    'Imported '+file.name:'Could not upload '+file.name+' ('+response.status+')'})
              .catch(()=>{row.textContent='Could not upload '+file.name});
          }
        }
      </script>
    </body>
    </html>
    """
    }
}
