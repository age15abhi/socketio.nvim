if exists("b:current_syntax")
  finish
endif

syn match sioDivider /^###.*$/
syn match sioComment /^\s*\(#\|\/\/\).*$/
syn match sioVariable /^\s*@[A-Za-z_][A-Za-z0-9_]*\s*=/ contains=sioVarName
syn match sioVarName /@[A-Za-z_][A-Za-z0-9_]*/ contained
syn match sioDirective /^\s*\(EMIT\|ACK\|LISTEN\|UNLISTEN\|CONNECT\|DISCONNECT\)\>/
syn match sioHeader /^\s*\(Ack\|Timeout\|Url\|URL\|Namespace\|Path\|Profile\|Token\|Auth\|Headers\|Query\|Transports\|Reconnection\):/
syn match sioPlaceholder /{{\$\?[A-Za-z_][A-Za-z0-9_.-]*}}/
syn match sioEnvVar /\${[A-Za-z_][A-Za-z0-9_]*}/

syn region sioJsonBlock start=/^\s*[\[{"]/ end=/^\ze###/ contains=sioJsonString,sioJsonNumber,sioJsonBool,sioPlaceholder,sioEnvVar keepend
syn region sioJsonString start=/"/ skip=/\\./ end=/"/ contained contains=sioPlaceholder,sioEnvVar
syn match sioJsonNumber /\<-\?\d\+\(\.\d\+\)\?\([eE][+-]\?\d\+\)\?\>/ contained
syn keyword sioJsonBool true false null contained

hi def link sioDivider Title
hi def link sioComment Comment
hi def link sioVariable Statement
hi def link sioVarName Identifier
hi def link sioDirective Keyword
hi def link sioHeader Type
hi def link sioPlaceholder Special
hi def link sioEnvVar Constant
hi def link sioJsonString String
hi def link sioJsonNumber Number
hi def link sioJsonBool Boolean

let b:current_syntax = "socketio"
