(defsystem "http-backend-winhttp"
  :version "0.1.6"
  :description "WinHTTP http-protocol backend — async I/O, streams, Windows proxy auth, WebSocket"
  :author "Nikolai Matiushev"
  :license "MIT"
  :depends-on ((:version "http-protocol" "0.14.0")
               "event-protocol"
               "ws-protocol"
               "quri"
               "cffi"
               "babel"
               "alexandria"
               "bordeaux-threads"
               "split-sequence"
               "trivial-gray-streams"
               (:feature (:or :win32 :windows :mswindows) "winhttp"))

  :serial t
  :pathname "src"
  :components ((:file "package")
               (:file "ffi")
               (:file "auth")
               (:file "chunk")
               (:file "stream")
               (:file "redirect")
               (:file "async")
               (:file "backend")
               (:file "websocket"))
  :in-order-to ((test-op (test-op "http-backend-winhttp/tests"))))

(defsystem "http-backend-winhttp/tests"
  :depends-on ("http-backend-winhttp" (:version "rove" "0.15.1") (:version "rove-fixtures" "0.1.2") "ws-protocol" "event-protocol")
  :pathname "tests"
  :serial t
  :components ((:file "package")
               (:file "backend-test")
               (:file "retry-test")
               (:file "http2-test")
               (:file "websocket-test"))
  :perform (test-op (o c)
             (unless (symbol-call :rove :run c)
               (error "tests failed for ~A" (component-name c)))))
