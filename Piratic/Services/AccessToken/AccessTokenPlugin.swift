//
//  AccessTokenPlugin.swift
//  Piratic

import Foundation
import KinoPubBackend

extension AccessToken: Token {}

struct AccessTokenPlugin: APIClientPlugin {

  private let accessTokenService: AccessTokenService

  init(accessTokenService: AccessTokenService) {
    self.accessTokenService = accessTokenService
  }

  func prepare(_ request: URLRequest) -> URLRequest {
    var request = request

    // Sign-out's `device/unlink` carries the token that is about to be cleared;
    // do not add a second Authorization header, and do not replace a caller-set one.
    if request.value(forHTTPHeaderField: "Authorization") == nil,
       let token: AccessToken = accessTokenService.token() {
      request.addValue("Bearer " + token.accessToken, forHTTPHeaderField: "Authorization")
    }

    return request
  }

  func willSend(_ request: URLRequest) {

  }

  func didReceive(_ response: URLResponse, data: Data?) {

  }
}
