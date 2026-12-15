import Foundation

enum OllamaChatEnvelope {
    static func content(_ response: Data, expectedModel: String, maximumPromptTokens: Int = 8192) throws -> Data {
        guard response.count <= OllamaPhotoAnalysis.maximumResponseBytes,
              let value = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              value["model"] as? String == expectedModel, value["done"] as? Bool == true, value["done_reason"] as? String == "stop",
              let message = value["message"] as? [String: Any], message["role"] as? String == "assistant",
              message["tool_calls"] == nil || (message["tool_calls"] as? [Any])?.isEmpty == true,
              let content = message["content"] as? String, content.utf8.count <= 64 * 1024,
              let eval = value["eval_count"] as? Int, (0...OllamaPhotoAnalysis.maximumOutputTokens).contains(eval),
              let prompt = value["prompt_eval_count"] as? Int, (1...maximumPromptTokens).contains(prompt) else { throw AIPhotoError.invalidResponse }
        return Data(content.utf8)
    }
}
