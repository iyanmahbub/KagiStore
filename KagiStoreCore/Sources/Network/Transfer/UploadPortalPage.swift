// Copyright (c) KagiStore. All rights reserved.

import Foundation

/// Browser upload page served by ``TransferHubServer``.
///
/// The profile/UDID inspector parses a provisioning profile locally in the browser; profile data is
/// never posted to the transfer server. The repository builder consumes the server's read-only IPA
/// catalog and emits a small `apps` feed compatible with KagiStore's source parser.
enum UploadPortalPage {
    static func render(accept: [String]) -> String {
        let acceptList = accept.map { ".\($0)" }.joined(separator: ",")
        let label = accept.map { $0.uppercased() }.joined(separator: ", ")
        return """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
      <meta name="color-scheme" content="light dark">
      <title>KagiStore Transfer Portal</title>
      <style>
        :root{color-scheme:light dark;font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text",sans-serif;
          background:#f5f5f7;color:#1d1d1f;--panel:#fff;--muted:#6e6e73;--line:rgba(128,128,128,.25)}
        @media(prefers-color-scheme:dark){:root{background:#1c1c1e;color:#f5f5f7;--panel:#2c2c2e}}
        *{box-sizing:border-box}body{max-width:1040px;margin:0 auto;padding:30px 18px 60px;line-height:1.45}
        h1{font-size:32px;letter-spacing:-.04em;margin:0 0 6px}h2{font-size:19px;letter-spacing:-.02em;margin:0 0 12px}
        p{color:var(--muted);margin:8px 0}.panel{background:var(--panel);border:1px solid var(--line);
          border-radius:18px;padding:20px;margin:16px 0;box-shadow:0 2px 10px rgba(0,0,0,.04)}
        .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:14px;margin:16px 0}
        label{display:grid;gap:6px;color:var(--muted);font-size:13px;margin:10px 0}
        input,select,textarea{width:100%;padding:10px 12px;border:1px solid var(--line);border-radius:10px;
          background:transparent;color:inherit;font:inherit}textarea{min-height:150px;resize:vertical;font-family:ui-monospace,monospace}
        button,.button{display:inline-flex;align-items:center;justify-content:center;border:0;border-radius:980px;
          background:#007aff;color:#fff;padding:10px 16px;font:inherit;font-weight:600;cursor:pointer;text-decoration:none}
        button.secondary,.button.secondary{background:rgba(128,128,128,.18);color:inherit}
        button:disabled{opacity:.5;cursor:not-allowed}.notice{border-left:3px solid #ff9f0a;padding:9px 12px;
          background:rgba(255,159,10,.08);border-radius:6px;color:inherit;font-size:13px}
        .status{font-size:13px;color:var(--muted);overflow-wrap:anywhere}.result{white-space:pre-wrap;overflow-wrap:anywhere;
          background:rgba(128,128,128,.08);padding:12px;border-radius:10px;font-size:13px}
        .drop{border:1px dashed #86868b;border-radius:16px;padding:36px 18px;text-align:center;
          background:rgba(128,128,128,.06);transition:border-color .15s,background .15s}
        .drop.active{border-color:#007aff;background:rgba(0,122,255,.08)}#files,#profile{max-width:100%}
        #files{position:absolute;width:1px;height:1px;opacity:0;pointer-events:none}
        ul{padding:0;list-style:none}li{padding:9px 0;border-bottom:1px solid var(--line)}
        .actions{display:flex;flex-wrap:wrap;gap:8px;margin-top:10px}.small{font-size:12px}
      </style>
    </head>
    <body>
      <header><h1>KagiStore Transfer Portal</h1>
        <p>Upload files and use local tools from a browser on the same network.</p>
        <p class="notice">This portal uses HTTP. Basic Authentication does not encrypt traffic. Use a trusted Wi-Fi network; avoid sending private keys or other secrets here.</p>
      </header>

      <section class="grid" aria-label="Transfer tools">
        <article class="panel">
          <h2>Local certificate inspector</h2>
          <p>The device's local HTTPS root certificate is public; its private key stays in Keychain. After installing it, enable full trust in Settings &gt; General &gt; About &gt; Certificate Trust Settings.</p>
          <div id="certificateStatus" class="result" aria-live="polite">Loading certificate summary…</div>
          <div class="actions"><a id="certificateDownload" class="button secondary" href="/api/certificate.cer">Download public root (.cer)</a></div>
        </article>

        <article class="panel">
          <h2>UDID & provisioning-profile tools</h2>
          <label>Device UDID<input id="udid" type="text" autocomplete="off" spellcheck="false" placeholder="Paste a device UDID"></label>
          <div class="actions"><button id="normalizeUDID" type="button">Normalize UDID</button></div>
          <label>Provisioning profile<input id="profile" type="file" accept=".mobileprovision"></label>
          <p class="small">The profile is parsed locally in this browser and is not uploaded. This tool does not verify the profile's CMS signature.</p>
          <div id="profileStatus" class="result" aria-live="polite">Choose a .mobileprovision file to inspect its UDID list and developer-certificate fingerprints.</div>
        </article>

        <article class="panel">
          <h2>Repository feed builder</h2>
          <label>Repository name<input id="sourceName" type="text" value="My Local Repo" maxlength="100"></label>
          <label>IPA file<select id="ipaFile"><option value="">Loading uploaded IPAs…</option></select></label>
          <label>App name<input id="appName" type="text" maxlength="100" placeholder="Example App"></label>
          <label>Bundle identifier<input id="bundleID" type="text" maxlength="255" spellcheck="false" placeholder="com.example.app"></label>
          <label>Version<input id="version" type="text" maxlength="64" placeholder="1.0"></label>
          <div class="actions"><button id="buildRepo" type="button">Build source JSON</button>
            <button id="downloadRepo" class="secondary" type="button" disabled>Download JSON</button></div>
          <label>Generated source feed<textarea id="repoOutput" readonly placeholder="The generated apps feed appears here."></textarea></label>
          <p class="small">The feed's IPA URL points to this portal, so clients can download it only while the server is reachable.</p>
          <p id="repositoryAuthNotice" class="notice small" hidden></p>
        </article>
      </section>

      <section class="panel">
        <h2>Upload files</h2>
        <p>Supported formats: \(label).</p>
        <div class="drop" id="drop"><p>Choose files or drop them here.</p>
          <button id="choose" type="button">Choose files</button>
          <input id="files" type="file" multiple accept="\(acceptList)"></div>
        <ul id="uploadStatus" aria-live="polite"></ul>
      </section>

      <script>
        const drop=document.getElementById('drop');
        const fileInput=document.getElementById('files');
        const uploadStatus=document.getElementById('uploadStatus');
        const ipaFile=document.getElementById('ipaFile');
        let builtFeed='';

        document.getElementById('choose').addEventListener('click',()=>fileInput.click());
        for(const event of ['dragenter','dragover'])drop.addEventListener(event,e=>{e.preventDefault();drop.classList.add('active')});
        for(const event of ['dragleave','drop'])drop.addEventListener(event,e=>{e.preventDefault();drop.classList.remove('active')});
        drop.addEventListener('drop',e=>upload(e.dataTransfer.files));
        fileInput.addEventListener('change',()=>upload(fileInput.files));

        function upload(files){
          for(const file of files){
            const row=document.createElement('li');
            row.textContent='Uploading '+file.name;
            uploadStatus.prepend(row);
            fetch('/upload?filename='+encodeURIComponent(file.name),{method:'PUT',body:file})
              .then(response=>{row.textContent=response.ok?'Imported '+file.name:'Could not upload '+file.name+' ('+response.status+')';if(response.ok)refreshIPAs();})
              .catch(()=>{row.textContent='Could not upload '+file.name});
          }
        }

        async function fetchJSON(path){
          const response=await fetch(path,{cache:'no-store'});
          if(!response.ok)throw new Error('Request failed ('+response.status+')');
          return response.json();
        }

        async function loadCertificate(){
          const output=document.getElementById('certificateStatus');
          try{
            const certificate=await fetchJSON('/api/certificate');
            output.textContent='Subject: '+certificate.subject+'\nSHA-256: '+certificate.sha256Fingerprint+'\nExpires: '+(certificate.expiresAt||'Unknown')+'\nOnly the public root certificate is downloadable.';
          }catch(error){output.textContent='Certificate summary unavailable: '+error.message;}
        }

        async function refreshIPAs(){
          const buildRepoButton=document.getElementById('buildRepo');
          const authNotice=document.getElementById('repositoryAuthNotice');
          try{
            const catalog=await fetchJSON('/api/files');
            const authenticationRequired=catalog.authenticationRequired===true;
            buildRepoButton.disabled=authenticationRequired;
            authNotice.hidden=!authenticationRequired;
            authNotice.textContent=authenticationRequired
              ? 'Password protection is enabled. This feed will not include credentials, so KagiStore cannot download its IPA until password protection is disabled.'
              : '';
            if(authenticationRequired){
              builtFeed='';
              document.getElementById('repoOutput').value='';
              document.getElementById('downloadRepo').disabled=true;
            }
            ipaFile.replaceChildren();
            const placeholder=document.createElement('option');
            placeholder.value='';placeholder.textContent=catalog.files.length?'Choose an uploaded IPA':'Upload an IPA first';
            ipaFile.append(placeholder);
            for(const file of catalog.files){
              const option=document.createElement('option');
              option.value=file.path;option.textContent=file.name+' ('+formatBytes(file.size)+')';
              ipaFile.append(option);
            }
          }catch(error){
            ipaFile.replaceChildren();
            const option=document.createElement('option');option.value='';option.textContent='IPA catalog unavailable';ipaFile.append(option);
          }
        }

        function formatBytes(value){
          if(!Number.isFinite(value)||value<0)return 'unknown size';
          const units=['B','KB','MB','GB'];let size=value,index=0;
          while(size>=1024&&index<units.length-1){size/=1024;index++;}
          return size.toFixed(index===0?0:1)+' '+units[index];
        }

        // A local HTTP origin is not always a secure context, so keep a digest fallback for profile inspection.
        const sha256RoundConstants=Uint32Array.from([
          0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
          0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
          0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
          0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
          0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
          0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
          0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
          0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
        ]);

        function rotateRight(value,count){return (value>>>count)|(value<<(32-count));}

        function sha256Bytes(bytes){
          const paddedLength=Math.ceil((bytes.length+9)/64)*64;
          const padded=new Uint8Array(paddedLength);
          padded.set(bytes);padded[bytes.length]=0x80;
          const bitLength=bytes.length*8;const view=new DataView(padded.buffer);
          view.setUint32(paddedLength-8,Math.floor(bitLength/0x100000000),false);
          view.setUint32(paddedLength-4,bitLength>>>0,false);
          const state=new Uint32Array([0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19]);
          const words=new Uint32Array(64);
          for(let offset=0;offset<paddedLength;offset+=64){
            for(let index=0;index<16;index++)words[index]=view.getUint32(offset+index*4,false);
            for(let index=16;index<64;index++){
              const x=words[index-15],y=words[index-2];
              const sigma0=rotateRight(x,7)^rotateRight(x,18)^(x>>>3);
              const sigma1=rotateRight(y,17)^rotateRight(y,19)^(y>>>10);
              words[index]=(words[index-16]+sigma0+words[index-7]+sigma1)>>>0;
            }
            let a=state[0],b=state[1],c=state[2],d=state[3];
            let e=state[4],f=state[5],g=state[6],h=state[7];
            for(let index=0;index<64;index++){
              const sum1=rotateRight(e,6)^rotateRight(e,11)^rotateRight(e,25);
              const choice=(e&f)^(~e&g);
              const temp1=(h+sum1+choice+sha256RoundConstants[index]+words[index])>>>0;
              const sum0=rotateRight(a,2)^rotateRight(a,13)^rotateRight(a,22);
              const majority=(a&b)^(a&c)^(b&c);
              const temp2=(sum0+majority)>>>0;
              h=g;g=f;f=e;e=(d+temp1)>>>0;d=c;c=b;b=a;a=(temp1+temp2)>>>0;
            }
            state[0]=(state[0]+a)>>>0;state[1]=(state[1]+b)>>>0;
            state[2]=(state[2]+c)>>>0;state[3]=(state[3]+d)>>>0;
            state[4]=(state[4]+e)>>>0;state[5]=(state[5]+f)>>>0;
            state[6]=(state[6]+g)>>>0;state[7]=(state[7]+h)>>>0;
          }
          const digest=new Uint8Array(32);const digestView=new DataView(digest.buffer);
          for(let index=0;index<state.length;index++)digestView.setUint32(index*4,state[index],false);
          return digest;
        }

        function normalizeUDID(value){
          const normalized=value.trim().replace(/[\s-]/g,'').toUpperCase();
          if(!/^[0-9A-F]{24,40}$/.test(normalized))throw new Error('Enter a UDID containing 24 to 40 hexadecimal characters.');
          return normalized;
        }

        document.getElementById('normalizeUDID').addEventListener('click',()=>{
          const field=document.getElementById('udid');
          try{field.value=normalizeUDID(field.value);renderProfile();}
          catch(error){document.getElementById('profileStatus').textContent=error.message;}
        });

        function parsePlistValue(node){
          switch(node.tagName){
          case 'dict':{
            const result=Object.create(null);const children=Array.from(node.children);
            if(children.length%2!==0)throw new Error('Malformed profile dictionary.');
            for(let index=0;index<children.length;index+=2){
              if(children[index].tagName!=='key')throw new Error('Malformed profile dictionary.');
              result[children[index].textContent]=parsePlistValue(children[index+1]);
            }
            return result;
          }
          case 'array':return Array.from(node.children).map(parsePlistValue);
          case 'string':case 'key':return node.textContent||'';
          case 'date':return node.textContent||'';
          case 'integer':case 'real':return Number(node.textContent);
          case 'true':return true;
          case 'false':return false;
          case 'data':return (node.textContent||'').replace(/\s/g,'');
          default:throw new Error('Unsupported profile plist value: '+node.tagName);
          }
        }

        async function readProvisioningProfile(file){
          if(file.size>16*1024*1024)throw new Error('Profile exceeds the 16 MiB inspection limit.');
          const text=await file.text();
          const start=text.indexOf('<plist');
          const closing=text.indexOf('</plist>',start);
          if(start<0||closing<0)throw new Error('Could not locate the embedded provisioning-profile plist.');
          const xml=text.slice(start,closing + '</plist>'.length);
          const document=new DOMParser().parseFromString(xml,'application/xml');
          if(document.querySelector('parsererror'))throw new Error('The embedded profile plist is malformed.');
          const plist=document.documentElement;
          if(plist.tagName!=='plist'||!plist.firstElementChild||plist.firstElementChild.tagName!=='dict')
            throw new Error('The profile does not contain a plist dictionary.');
          return parsePlistValue(plist.firstElementChild);
        }

        async function certificateFingerprints(values){
          const certificates=Array.isArray(values)?values:[];
          const results=[];
          for(const encoded of certificates.slice(0,16)){
            try{
              const binary=atob(encoded);const bytes=new Uint8Array(binary.length);
              for(let index=0;index<binary.length;index++)bytes[index]=binary.charCodeAt(index);
              let digest;
              try{
                if(!globalThis.crypto||!globalThis.crypto.subtle)throw new Error('Web Crypto is unavailable.');
                digest=new Uint8Array(await globalThis.crypto.subtle.digest('SHA-256',bytes));
              }catch(_){digest=sha256Bytes(bytes);}
              const fingerprint=Array.from(digest,byte=>byte.toString(16).padStart(2,'0')).join('');
              results.push(fingerprint);
            }catch(_){results.push('Unable to fingerprint certificate data');}
          }
          return results;
        }

        let currentProfile=null;
        document.getElementById('profile').addEventListener('change',async event=>{
          const file=event.target.files&&event.target.files[0];
          currentProfile=null;
          if(!file){document.getElementById('profileStatus').textContent='Choose a .mobileprovision file to inspect.';return;}
          const output=document.getElementById('profileStatus');
          output.textContent='Reading profile locally…';
          try{currentProfile=await readProvisioningProfile(file);await renderProfile();}
          catch(error){output.textContent='Profile inspection failed: '+error.message;}
        });

        async function renderProfile(){
          const output=document.getElementById('profileStatus');
          if(!currentProfile)return;
          const entitlements=currentProfile.Entitlements||{};
          const devices=Array.isArray(currentProfile.ProvisionedDevices)?currentProfile.ProvisionedDevices:[];
          let target='';let included=false;
          try{
            target=normalizeUDID(document.getElementById('udid').value);
            included=Boolean(currentProfile.ProvisionsAllDevices)||devices.some(value=>{
              try{return normalizeUDID(String(value))===target;}catch(_){return false;}
            });
          }catch(_){target='';}
          const fingerprints=await certificateFingerprints(currentProfile.DeveloperCertificates);
          const lines=[
            'Profile: '+(currentProfile.Name||'Unnamed'),
            'Team: '+(currentProfile.TeamName||'Unknown')+' ('+((currentProfile.TeamIdentifier||[])[0]||'Unknown')+')',
            'Application ID: '+(entitlements['application-identifier']||'Unknown'),
            'Expires: '+(currentProfile.ExpirationDate||'Unknown'),
            'Provisioned devices: '+devices.length+(currentProfile.ProvisionsAllDevices?' (all devices)':''),
            'UDID match: '+(target?(included?'included':'not included'):'enter a valid UDID to compare'),
            'Developer certificate SHA-256: '+(fingerprints.length?fingerprints.join(', '):'none found'),
            'Signature verified: no — this browser tool only inspects plist fields.'
          ];
          output.textContent=lines.join('\n');
        }
        document.getElementById('udid').addEventListener('input',()=>{renderProfile();});

        document.getElementById('buildRepo').addEventListener('click',()=>{
          const sourceName=document.getElementById('sourceName').value.trim();
          const appName=document.getElementById('appName').value.trim();
          const bundleIdentifier=document.getElementById('bundleID').value.trim();
          const version=document.getElementById('version').value.trim();
          const filePath=ipaFile.value;
          if(!filePath){alert('Upload or choose an IPA first.');return;}
          if(!sourceName||!appName||!version||!/^([A-Za-z0-9-]+\.)+[A-Za-z0-9-]+$/.test(bundleIdentifier)){
            alert('Enter a repo name, app name, version, and valid bundle identifier.');return;
          }
          const downloadURL=new URL(filePath,location.origin).href;
          const feed={name:sourceName,apps:[{name:appName,bundleIdentifier,version,downloadURL}]};
          builtFeed=JSON.stringify(feed,null,2);
          document.getElementById('repoOutput').value=builtFeed;
          document.getElementById('downloadRepo').disabled=false;
        });

        document.getElementById('downloadRepo').addEventListener('click',()=>{
          if(!builtFeed)return;
          const url=URL.createObjectURL(new Blob([builtFeed],{type:'application/json'}));
          const link=document.createElement('a');link.href=url;link.download='app-source.json';link.click();
          setTimeout(()=>URL.revokeObjectURL(url),1000);
        });

        loadCertificate();
        refreshIPAs();
      </script>
    </body>
    </html>
    """
    }
}
