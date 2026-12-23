# COnnx

A small C wrapper over ONNX Runtime's C API, for the photo feature model on Windows and Linux
(the Mac uses Vision). The runtime is loaded when the app runs (`onnxruntime.dll`,
`libonnxruntime.so.1`), so building needs no ONNX Runtime install. Without it, photo similarity
reports itself unavailable, as before.

`onnxruntime/` holds ONNX Runtime 1.29.0's C headers, unchanged (MIT, see its LICENSE). The code
asks for C API version 17 but refuses runtimes before 1.20, which cannot read today's models
(ONNX IR version 10). Windows 11 carries an older copy in System32 for Windows ML, so the app
passes its own `onnxruntime.dll` by full path.
