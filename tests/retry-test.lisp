(in-package #:http-backend-winhttp/tests)

;;; SEND's retry policy (#28), without WinHTTP: SEND-ASYNC is scripted and the
;;; event loop is a list of thunks.

(defclass list-event-backend (event-protocol:event-backend) ())

(defclass list-loop (event-protocol:event-loop)
  ((queue :initform '() :accessor list-loop-queue)
   (stop-p :initform nil :accessor list-loop-stop-p)))

(defmethod event-protocol:make-event-loop ((backend list-event-backend) &key)
  (make-instance 'list-loop :backend backend))

(defmethod event-protocol:sleep* ((backend list-event-backend) (loop list-loop)
                                  seconds &key callback)
  (declare (ignore seconds))
  (setf (list-loop-queue loop) (append (list-loop-queue loop) (list callback))))

(defmethod event-protocol:run ((backend list-event-backend) (loop list-loop)
                               &key stop-when-idle)
  (declare (ignore stop-when-idle))
  (loop until (or (shiftf (list-loop-stop-p loop) nil)
                  (null (list-loop-queue loop)))
        do (funcall (pop (list-loop-queue loop)))))

(defmethod event-protocol:stop ((backend list-event-backend) (loop list-loop))
  (setf (list-loop-stop-p loop) t))

(defclass scripted-backend (winhttp-backend)
  ((answers :initarg :answers :accessor backend-answers
            :documentation "Per attempt: a status, a condition type, or :HANG.")
   (attempts :initform 0 :accessor backend-attempts)
   (canceled :initform 0 :accessor backend-canceled)))

(defmethod send-async ((backend scripted-backend) client request
                       &key callback error-callback)
  (declare (ignore client))
  (incf (backend-attempts backend))
  (let ((answer (pop (backend-answers backend))))
    (cond ((eq answer :hang))
          ((integerp answer)
           (funcall callback (make-instance 'http-response
                                            :status answer :body #()
                                            :headers (make-hash-table :test 'equal)
                                            :request request)))
          (t (funcall error-callback (make-condition answer :message "scripted")))))
  backend)

(defmethod cancel-request ((backend scripted-backend) handle)
  (incf (backend-canceled backend))
  handle)

(defun %send-scripted (method answers &key (retry 3))
  "→ the status or the condition's type, the attempts, the cancelled ones."
  (let* ((backend (make-instance 'scripted-backend :answers answers))
         (event-protocol:*event-backend* (make-instance 'list-event-backend))
         (event-protocol:*event-loop*
           (event-protocol:make-event-loop event-protocol:*event-backend*)))
    (values (handler-case
                (response-status
                 (send backend (make-http-client backend)
                       (make-http-request
                        :method method :url "http://example.com/"
                        :retry (make-http-retry :total retry :backoff-factor 0))))
              (http-error (c) (type-of c)))
            (backend-attempts backend)
            (backend-canceled backend))))

(deftest send-follows-the-retry-policy
  (testing "a POST that timed out is not sent again"
    (ok (equal '(http-timeout-error 1 1)
               (multiple-value-list (%send-scripted :post '(:hang 200))))))
  (testing "a GET that timed out is, with the first attempt cancelled"
    (ok (equal '(200 2 1)
               (multiple-value-list (%send-scripted :get '(:hang 200))))))
  (testing "503 is a retry status"
    (ok (equal '(200 2 0)
               (multiple-value-list (%send-scripted :get '(503 200))))))
  (testing "the last failure reaches the caller"
    (ok (equal '(http-connection-error 2 0)
               (multiple-value-list
                (%send-scripted :get '(http-connection-error http-connection-error)
                                :retry 1))))))
