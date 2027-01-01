class A extends B { constructor() { super(); super.x; } static #p = 1; #m() {} get #g() { return this.#p; } static { this.y = 2; } [k] = 3; static async *[s]() {} }
